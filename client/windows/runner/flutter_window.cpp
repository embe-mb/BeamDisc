#include "flutter_window.h"

#include <algorithm>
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
        if (name == "fitVideo") {
          const auto* list = std::get_if<flutter::EncodableList>(call.arguments());
          if (!list || list->size() != 4) return result->Error("bad_args", "expected [w, h, extraW, extraH]");
          int v[4];
          for (int i = 0; i < 4; ++i) {
            const auto* n = std::get_if<int32_t>(&(*list)[i]);
            if (!n || *n < 0 || *n > 20000) return result->Error("bad_args", "expected sizes in pixels");
            v[i] = *n;
          }
          return result->Success(flutter::EncodableValue(FitVideo(v[0], v[1], v[2], v[3])));
        }
        if (name == "restoreSize") {
          RestoreSize();
          return result->Success();
        }
        if (name == "refreshRates") return result->Success(RefreshRates());
        if (name == "displayHz") return result->Success(flutter::EncodableValue(DisplayHz()));
        if (name == "setRefresh") {
          const auto* hz = std::get_if<int32_t>(call.arguments());
          if (!hz || *hz < 20 || *hz > 500) return result->Error("bad_args", "expected a rate in Hz");
          return result->Success(flutter::EncodableValue(SetRefresh(*hz)));
        }
        if (name == "hdrScreen") return result->Success(flutter::EncodableValue(VideoWindow::ScreenIsHdr(GetHandle())));
        if (name == "videoOpen") {
          return result->Success(flutter::EncodableValue(static_cast<int64_t>(video_.Open(GetHandle()))));
        }
        if (name == "videoPlace") {
          const auto* list = std::get_if<flutter::EncodableList>(call.arguments());
          if (!list || list->size() != 5) return result->Error("bad_args", "expected [x, y, w, h, number]");
          int v[4];
          for (int i = 0; i < 4; ++i) {
            const auto* n = std::get_if<int32_t>(&(*list)[i]);
            if (!n || *n < -20000 || *n > 20000) return result->Error("bad_args", "expected a place in pixels");
            v[i] = *n;
          }
          const auto* number = std::get_if<int32_t>(&(*list)[4]);
          if (!number) return result->Error("bad_args", "expected a number");
          video_.Place(*number, RECT{v[0], v[1], v[0] + std::max(v[2], 0), v[1] + std::max(v[3], 0)});
          return result->Success();
        }
        if (name == "videoClose") {
          // A handle from videoOpen: only windows of ours are ever closed.
          const auto* n = std::get_if<int32_t>(call.arguments());
          const auto* big = std::get_if<int64_t>(call.arguments());
          if (!n && !big) return result->Error("bad_args", "expected a window");
          video_.Close(n ? *n : *big);
          return result->Success();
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

// Size the window so the picture shows at the video's own size (scaled for
// the monitor's DPI, as everything else is), plus the window's own controls
// around it, never larger than 90% of the monitor's work area. The window
// keeps its centre. Left alone (false) while fullscreen, maximised or minimised.
bool FlutterWindow::FitVideo(int video_w, int video_h, int extra_w, int extra_h) {
  HWND hwnd = GetHandle();
  if (!hwnd || fullscreen_ || IsZoomed(hwnd) || IsIconic(hwnd) || video_w <= 0 || video_h <= 0) return false;
  if (!size_saved_) {
    size_saved_ = GetWindowPlacement(hwnd, &size_placement_) != 0;
  }
  MONITORINFO mi = {sizeof(mi)};
  if (!GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &mi)) return false;
  const double scale = GetDpiForWindow(hwnd) / 96.0;
  const RECT& work = mi.rcWork;
  const LONG max_w = (work.right - work.left) * 9 / 10, max_h = (work.bottom - work.top) * 9 / 10;
  // The frame around the client area.
  RECT frame = {0, 0, 100, 100};
  AdjustWindowRectExForDpi(&frame, static_cast<DWORD>(GetWindowLongPtr(hwnd, GWL_STYLE)), FALSE,
                           static_cast<DWORD>(GetWindowLongPtr(hwnd, GWL_EXSTYLE)), GetDpiForWindow(hwnd));
  const LONG frame_w = frame.right - frame.left - 100, frame_h = frame.bottom - frame.top - 100;
  // Shrink the picture, keeping its shape, until the window fits.
  double pic_w = video_w * scale, pic_h = video_h * scale;
  const double room_w = max_w - frame_w - extra_w, room_h = max_h - frame_h - extra_h;
  if (room_w <= 0 || room_h <= 0) return true;
  const double shrink = std::min(1.0, std::min(room_w / pic_w, room_h / pic_h));
  pic_w *= shrink;
  pic_h *= shrink;
  const LONG w = static_cast<LONG>(pic_w + 0.5) + extra_w + frame_w;
  const LONG h = static_cast<LONG>(pic_h + 0.5) + extra_h + frame_h;
  RECT now;
  if (!GetWindowRect(hwnd, &now)) return false;
  LONG x = (now.left + now.right) / 2 - w / 2, y = (now.top + now.bottom) / 2 - h / 2;
  x = std::max(work.left, std::min(x, work.right - w));
  y = std::max(work.top, std::min(y, work.bottom - h));
  SetWindowPos(hwnd, nullptr, x, y, w, h, SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_NOACTIVATE);
  return true;
}

// Back to the size the window had before the first FitVideo.
void FlutterWindow::RestoreSize() {
  HWND hwnd = GetHandle();
  if (!hwnd || !size_saved_) return;
  size_saved_ = false;
  if (fullscreen_) {
    saved_placement_ = size_placement_;  // leaving fullscreen goes back to it
    return;
  }
  SetWindowPlacement(hwnd, &size_placement_);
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
  // The picture's own window stays right under this one.
  if (message == WM_WINDOWPOSCHANGED) video_.Follow();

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
