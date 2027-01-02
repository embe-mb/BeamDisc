#include "video_window.h"

#include <dwmapi.h>
#include <dxgi1_6.h>

namespace {

constexpr wchar_t kClass[] = L"BEAMDISC_VIDEO_WINDOW";

LRESULT CALLBACK Proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
  switch (message) {
    case WM_MOUSEACTIVATE:
      return MA_NOACTIVATE;
    case WM_CLOSE:
      return 0;  // only Close() ends it
  }
  return DefWindowProc(window, message, wparam, lparam);
}

bool Register() {
  static const bool done = [] {
    WNDCLASS c{};
    c.lpfnWndProc = Proc;
    c.hInstance = GetModuleHandle(nullptr);
    c.hCursor = LoadCursor(nullptr, IDC_ARROW);
    c.hbrBackground = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
    c.lpszClassName = kClass;
    return RegisterClass(&c) != 0;
  }();
  return done;
}

}  // namespace

VideoWindow::~VideoWindow() {
  for (HWND w : open_) DestroyWindow(w);
}

bool VideoWindow::ScreenIsHdr(HWND window) {
  const HMONITOR monitor = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
  IDXGIFactory1* factory = nullptr;
  if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) return false;
  bool hdr = false;
  IDXGIAdapter1* adapter = nullptr;
  for (UINT a = 0; factory->EnumAdapters1(a, &adapter) == S_OK; ++a) {
    IDXGIOutput* output = nullptr;
    for (UINT o = 0; adapter->EnumOutputs(o, &output) == S_OK; ++o) {
      IDXGIOutput6* six = nullptr;
      DXGI_OUTPUT_DESC1 d{};
      if (SUCCEEDED(output->QueryInterface(IID_PPV_ARGS(&six)))) {
        if (SUCCEEDED(six->GetDesc1(&d)) && d.Monitor == monitor) {
          hdr = d.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020;
        }
        six->Release();
      }
      output->Release();
    }
    adapter->Release();
  }
  factory->Release();
  return hdr;
}

void VideoWindow::SeeThrough(HWND window, bool on) {
  // Windows uses what Flutter leaves transparent only for a window that asks
  // for the blur of old: an empty area to blur turns that on without a blur.
  DWM_BLURBEHIND b{};
  b.dwFlags = DWM_BB_ENABLE | DWM_BB_BLURREGION;
  b.fEnable = on;
  b.hRgnBlur = CreateRectRgn(0, 0, -1, -1);
  DwmEnableBlurBehindWindow(window, &b);
  DeleteObject(b.hRgnBlur);
}

int64_t VideoWindow::Open(HWND over) {
  if (!over || !Register()) return 0;
  // (No owner: an owned window is always in front of its owner.)
  HWND w = CreateWindowEx(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, kClass, L"BeamDisc video",
                          WS_POPUP | WS_CLIPCHILDREN, 0, 0, 16, 16, nullptr, nullptr,
                          GetModuleHandle(nullptr), nullptr);
  if (!w) return 0;
  HWND picture = CreateWindowEx(WS_EX_NOACTIVATE, kClass, L"", WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN,
                                0, 0, 16, 16, w, nullptr, GetModuleHandle(nullptr), nullptr);
  if (!picture) {
    DestroyWindow(w);
    return 0;
  }
  if (current_) ShowWindow(current_, SW_HIDE);
  open_.insert(w);
  current_ = w;
  picture_ = picture;
  over_ = over;
  GetClientRect(over, &place_);
  SeeThrough(over, true);
  Follow();
  return reinterpret_cast<int64_t>(picture);
}

void VideoWindow::Place(int number, const RECT& place) {
  if (number <= placed_) return;  // older than what's there
  placed_ = number;
  place_ = place;
  Follow();
}

void VideoWindow::Follow() {
  if (!current_ || !over_) return;
  if (IsIconic(over_) || !IsWindowVisible(over_)) {
    ShowWindow(current_, SW_HIDE);
    return;
  }
  RECT all;
  POINT at = {0, 0};
  GetClientRect(over_, &all);
  ClientToScreen(over_, &at);
  SetWindowPos(picture_, nullptr, place_.left, place_.top, place_.right - place_.left, place_.bottom - place_.top,
               SWP_NOACTIVATE | SWP_NOZORDER);
  SetWindowPos(current_, over_, at.x, at.y, all.right, all.bottom,
               SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_SHOWWINDOW);
}

void VideoWindow::Close(int64_t handle) {
  HWND w = nullptr;
  for (HWND o : open_) {
    if (GetAncestor(reinterpret_cast<HWND>(handle), GA_PARENT) == o) w = o;
  }
  if (!w) return;
  open_.erase(w);
  if (w == current_) {
    current_ = picture_ = nullptr;
    SeeThrough(over_, false);
  }
  DestroyWindow(w);
}
