#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/encodable_value.h>

#include <memory>

#include "video_window.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  // Borderless fullscreen for the player ("beamdisc/window" channel).
  void SetFullScreen(bool on);

  // The window fitted to the video while a disc plays ("beamdisc/window":
  // fitVideo, restoreSize).
  bool FitVideo(int video_w, int video_h, int extra_w, int extra_h);
  void RestoreSize();
  bool size_saved_ = false;
  WINDOWPLACEMENT size_placement_ = {sizeof(WINDOWPLACEMENT)};

  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> window_channel_;
  bool fullscreen_ = false;

  // HDR: the picture in a window of its own under this one ("beamdisc/window":
  // hdrScreen, videoOpen, videoPlace, videoClose).
  VideoWindow video_;
  LONG_PTR saved_style_ = 0;

  // The refresh rate of the monitor the window is on, matched to a disc
  // while it plays ("beamdisc/window": refreshRates, setRefresh,
  // restoreRefresh). The change is temporary (CDS_FULLSCREEN): the
  // monitor's saved mode is never touched, and is put back on restore and
  // when the window closes.
  flutter::EncodableValue RefreshRates();
  double DisplayHz();
  bool SetRefresh(int hz);
  void RestoreRefresh();
  std::wstring refresh_device_;  // the monitor changed, if any
  WINDOWPLACEMENT saved_placement_ = {sizeof(WINDOWPLACEMENT)};
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
