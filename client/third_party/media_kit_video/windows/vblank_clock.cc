#include "vblank_clock.h"

#include <chrono>
#include <string>
#include <vector>

using Microsoft::WRL::ComPtr;

VBlankClock::VBlankClock(HWND window, std::function<void()> on_vblank, std::function<void(double)> on_rate)
    : window_(window), on_vblank_(std::move(on_vblank)), on_rate_(std::move(on_rate)) {
  thread_ = std::thread(&VBlankClock::Run, this);
}

VBlankClock::~VBlankClock() {
  stop_ = true;
  if (thread_.joinable()) {
    thread_.join();
  }
}

ComPtr<IDXGIOutput> VBlankClock::OutputFor(HMONITOR monitor) {
  ComPtr<IDXGIFactory1> factory;
  if (FAILED(::CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) {
    return nullptr;
  }
  ComPtr<IDXGIAdapter1> adapter;
  for (UINT a = 0; factory->EnumAdapters1(a, &adapter) != DXGI_ERROR_NOT_FOUND; ++a) {
    ComPtr<IDXGIOutput> output;
    for (UINT o = 0; adapter->EnumOutputs(o, &output) != DXGI_ERROR_NOT_FOUND; ++o) {
      DXGI_OUTPUT_DESC desc;
      if (SUCCEEDED(output->GetDesc(&desc)) && desc.Monitor == monitor) {
        return output;
      }
    }
  }
  return nullptr;
}

double VBlankClock::RefreshRate(IDXGIOutput* output) {
  DXGI_OUTPUT_DESC desc;
  if (output == nullptr || FAILED(output->GetDesc(&desc))) return 0;
  UINT32 npaths = 0, nmodes = 0;
  if (::GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &npaths, &nmodes) != ERROR_SUCCESS) return 0;
  std::vector<DISPLAYCONFIG_PATH_INFO> paths(npaths);
  std::vector<DISPLAYCONFIG_MODE_INFO> modes(nmodes);
  if (::QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &npaths, paths.data(), &nmodes, modes.data(), nullptr) !=
      ERROR_SUCCESS) {
    return 0;
  }
  for (UINT32 i = 0; i < npaths; ++i) {
    DISPLAYCONFIG_SOURCE_DEVICE_NAME src = {};
    src.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
    src.header.size = sizeof(src);
    src.header.adapterId = paths[i].sourceInfo.adapterId;
    src.header.id = paths[i].sourceInfo.id;
    if (::DisplayConfigGetDeviceInfo(&src.header) != ERROR_SUCCESS ||
        std::wstring(src.viewGdiDeviceName) != desc.DeviceName) {
      continue;
    }
    const DISPLAYCONFIG_RATIONAL& r = paths[i].targetInfo.refreshRate;
    return r.Denominator ? static_cast<double>(r.Numerator) / r.Denominator : 0;
  }
  return 0;
}

void VBlankClock::Run() {
  // Timing matters more than throughput here: a late wake-up is a late
  // swap report.
  ::SetThreadPriority(::GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL);
  HMONITOR monitor = nullptr;
  ComPtr<IDXGIOutput> output;
  auto checked = std::chrono::steady_clock::time_point();
  while (!stop_) {
    // Follow the window to another monitor (checked twice a second).
    const auto now = std::chrono::steady_clock::now();
    if (now - checked > std::chrono::milliseconds(500)) {
      checked = now;
      const HMONITOR m = ::MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST);
      if (m != monitor || output == nullptr) {
        monitor = m;
        output = OutputFor(m);
        // The rate mpv paces frames for must be this monitor's too.
        const double hz = RefreshRate(output.Get());
        if (hz > 1 && !stop_) on_rate_(hz);
      }
    }
    if (output == nullptr || FAILED(output->WaitForVBlank())) {
      // No output (a remote session, a display change under way): no
      // reports, so mpv falls back to its own timing for a moment.
      output = nullptr;
      ::Sleep(100);
      continue;
    }
    if (!stop_) {
      on_vblank_();
    }
  }
}
