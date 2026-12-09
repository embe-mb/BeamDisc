// The vertical blanks of the monitor a window is on, reported to mpv.
//
// Flutter puts the video texture on screen when it composites, and on
// Windows it composites in step with the fastest monitor (DWM's clock), not
// with the one the window is on: a window on a 75 Hz screen next to a
// 165 Hz one is composited 165 times a second. Swaps reported from there
// gave mpv the wrong display timing. This waits on the window's own
// monitor's vblank (DXGI) on a thread of its own and reports each one, so
// display-sync paces frames to the screen the picture is actually shown on.

#ifndef VBLANK_CLOCK_H_
#define VBLANK_CLOCK_H_

#include <Windows.h>
#include <dxgi.h>
#include <wrl/client.h>

#include <atomic>
#include <functional>
#include <thread>

class VBlankClock {
 public:
  // Calls |on_vblank| once per vertical blank of |window|'s monitor until
  // destroyed. The window may move to another monitor at any time:
  // |on_rate| gets the exact refresh rate (Hz) of each monitor it lands on.
  VBlankClock(HWND window, std::function<void()> on_vblank, std::function<void(double)> on_rate);

  // The exact refresh rate of the display |output| shows (74.973, 165.0),
  // or 0 if Windows doesn't say.
  static double RefreshRate(IDXGIOutput* output);
  ~VBlankClock();

  VBlankClock(const VBlankClock&) = delete;
  VBlankClock& operator=(const VBlankClock&) = delete;

 private:
  void Run();
  // The DXGI output showing |monitor|, or null.
  Microsoft::WRL::ComPtr<IDXGIOutput> OutputFor(HMONITOR monitor);

  HWND window_;
  std::function<void()> on_vblank_;
  std::function<void(double)> on_rate_;
  std::atomic<bool> stop_{false};
  std::thread thread_;
};

#endif  // VBLANK_CLOCK_H_
