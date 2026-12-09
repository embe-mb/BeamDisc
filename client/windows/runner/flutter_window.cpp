#include "flutter_window.h"

#include <optional>
#include <set>
#include <string>
#include <vector>

#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  // A few fixed methods with checked arguments; nothing else is accepted.
  window_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "beamdisc/window",
      &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        const std::string& name = call.method_name();
        if (name == "setFullScreen") {
          const auto* on = std::get_if<bool>(call.arguments());
          if (!on) return result->Error("bad_args", "expected a bool");
          SetFullScreen(*on);
          return result->Success();
        }
        if (name == "refreshRates") return result->Success(RefreshRates());
        if (name == "displayHz") return result->Success(flutter::EncodableValue(DisplayHz()));
        if (name == "setRefresh") {
          const auto* hz = std::get_if<int32_t>(call.arguments());
          if (!hz || *hz < 20 || *hz > 500) return result->Error("bad_args", "expected a rate in Hz");
          return result->Success(flutter::EncodableValue(SetRefresh(*hz)));
        }
        if (name == "restoreRefresh") {
          RestoreRefresh();
          return result->Success();
        }
        result->NotImplemented();
      });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetFullScreen(bool on) {
  HWND hwnd = GetHandle();
  if (!hwnd || on == fullscreen_) return;
  if (on) {
    // Cover the monitor the window is on, without the frame.
    MONITORINFO mi = {sizeof(mi)};
    if (!GetWindowPlacement(hwnd, &saved_placement_) ||
        !GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &mi)) {
      return;
    }
    saved_style_ = GetWindowLongPtr(hwnd, GWL_STYLE);
    SetWindowLongPtr(hwnd, GWL_STYLE, saved_style_ & ~WS_OVERLAPPEDWINDOW);
    const RECT& r = mi.rcMonitor;
    SetWindowPos(hwnd, HWND_TOP, r.left, r.top, r.right - r.left, r.bottom - r.top,
                 SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  } else {
    SetWindowLongPtr(hwnd, GWL_STYLE, saved_style_);
    SetWindowPlacement(hwnd, &saved_placement_);
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  }
  fullscreen_ = on;
}

// The monitor the window is on ("\\.\DISPLAY2").
static std::wstring MonitorDevice(HWND hwnd) {
  MONITORINFOEXW mi = {};
  mi.cbSize = sizeof(mi);
  if (!hwnd || !GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &mi)) return L"";
  return mi.szDevice;
}

static bool SameShape(const DEVMODEW& a, const DEVMODEW& b) {
  return a.dmPelsWidth == b.dmPelsWidth && a.dmPelsHeight == b.dmPelsHeight &&
         a.dmBitsPerPel == b.dmBitsPerPel && a.dmDisplayOrientation == b.dmDisplayOrientation;
}

// The exact refresh rate of the window's monitor (74.973, 59.940...), from
// the display path's own timing; 0 if Windows doesn't say.
double FlutterWindow::DisplayHz() {
  const std::wstring dev = MonitorDevice(GetHandle());
  if (dev.empty()) return 0;
  UINT32 npaths = 0, nmodes = 0;
  if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &npaths, &nmodes) != ERROR_SUCCESS) return 0;
  std::vector<DISPLAYCONFIG_PATH_INFO> paths(npaths);
  std::vector<DISPLAYCONFIG_MODE_INFO> modes(nmodes);
  if (QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &npaths, paths.data(), &nmodes, modes.data(), nullptr) !=
      ERROR_SUCCESS) {
    return 0;
  }
  for (UINT32 i = 0; i < npaths; ++i) {
    DISPLAYCONFIG_SOURCE_DEVICE_NAME src = {};
    src.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
    src.header.size = sizeof(src);
    src.header.adapterId = paths[i].sourceInfo.adapterId;
    src.header.id = paths[i].sourceInfo.id;
    if (DisplayConfigGetDeviceInfo(&src.header) != ERROR_SUCCESS || dev != src.viewGdiDeviceName) continue;
    const DISPLAYCONFIG_RATIONAL& r = paths[i].targetInfo.refreshRate;
    return r.Denominator ? static_cast<double>(r.Numerator) / r.Denominator : 0;
  }
  return 0;
}

// {"current": Hz, "rates": [Hz...]}: the rates the window's monitor offers
// at its current resolution. Windows names 59.94 Hz "59", 23.976 Hz "23".
flutter::EncodableValue FlutterWindow::RefreshRates() {
  const std::wstring dev = MonitorDevice(GetHandle());
  DEVMODEW cur = {};
  cur.dmSize = sizeof(cur);
  if (dev.empty() || !EnumDisplaySettingsW(dev.c_str(), ENUM_CURRENT_SETTINGS, &cur)) {
    return flutter::EncodableValue();
  }
  std::set<int32_t> rates;
  DEVMODEW m = {};
  m.dmSize = sizeof(m);
  for (DWORD i = 0; EnumDisplaySettingsW(dev.c_str(), i, &m); ++i) {
    if (SameShape(m, cur) && m.dmDisplayFrequency > 1) rates.insert(static_cast<int32_t>(m.dmDisplayFrequency));
  }
  flutter::EncodableList list;
  for (int32_t r : rates) list.push_back(flutter::EncodableValue(r));
  return flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("current"), flutter::EncodableValue(static_cast<int32_t>(cur.dmDisplayFrequency))},
      {flutter::EncodableValue("rates"), flutter::EncodableValue(list)},
  });
}

bool FlutterWindow::SetRefresh(int hz) {
  const std::wstring dev = MonitorDevice(GetHandle());
  DEVMODEW cur = {};
  cur.dmSize = sizeof(cur);
  if (dev.empty() || !EnumDisplaySettingsW(dev.c_str(), ENUM_CURRENT_SETTINGS, &cur)) return false;
  if (static_cast<int>(cur.dmDisplayFrequency) == hz) return true;
  // Another monitor was changed before (the window moved): put it back first.
  if (!refresh_device_.empty() && refresh_device_ != dev) RestoreRefresh();
  DEVMODEW m = {};
  m.dmSize = sizeof(m);
  for (DWORD i = 0; EnumDisplaySettingsW(dev.c_str(), i, &m); ++i) {
    if (!SameShape(m, cur) || static_cast<int>(m.dmDisplayFrequency) != hz) continue;
    m.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_BITSPERPEL | DM_DISPLAYFREQUENCY;
    if (ChangeDisplaySettingsExW(dev.c_str(), &m, nullptr, CDS_FULLSCREEN, nullptr) != DISP_CHANGE_SUCCESSFUL) {
      return false;
    }
    refresh_device_ = dev;
    return true;
  }
  return false;
}

void FlutterWindow::RestoreRefresh() {
  if (refresh_device_.empty()) return;
  // Back to the mode saved for that monitor.
  ChangeDisplaySettingsExW(refresh_device_.c_str(), nullptr, nullptr, 0, nullptr);
  refresh_device_.clear();
}

void FlutterWindow::OnDestroy() {
  RestoreRefresh();
  window_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
