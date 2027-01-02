#ifndef RUNNER_VIDEO_WINDOW_H_
#define RUNNER_VIDEO_WINDOW_H_

#include <windows.h>

#include <cstdint>
#include <set>

// The picture of an HDR film, in a window of its own right under the app's.
//
// Flutter draws in 8-bit SDR, and so would anything it shows as a texture. A
// window that mpv draws into itself can be HDR. The app's window is see-through
// while it's open: where Flutter draws nothing, the picture shows. This one is
// black and as large as the app's, with the picture in a child window, so that
// a place Flutter hasn't drawn yet (while the size changes) is never a gap.
class VideoWindow {
 public:
  ~VideoWindow();

  // Whether the screen |window| is on is in HDR now.
  static bool ScreenIsHdr(HWND window);

  // Opens a window under |over| and returns its handle, for mpv's "wid"
  // option (0 if it can't).
  int64_t Open(HWND over);

  // Where the picture goes, in pixels of the app's client area.
  void Place(int number, const RECT& place);

  // |over| moved, changed size, came to the front or was minimised.
  void Follow();

  // Closes a window [Open] returned. mpv must have let go of it.
  void Close(int64_t handle);

 private:
  static void SeeThrough(HWND window, bool on);

  HWND over_ = nullptr;
  HWND current_ = nullptr;  // the one that shows; older ones wait for Close
  HWND picture_ = nullptr;  // its child, where mpv draws
  std::set<HWND> open_;
  int placed_ = 0;  // the number of the last place
  RECT place_ = {};
};

#endif  // RUNNER_VIDEO_WINDOW_H_
