import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import 'settings.dart';

/// The app's window on computers: fullscreen or windowed, through the
/// runner (windows/runner/flutter_window.cpp, linux/runner/my_application.cc).
class AppWindow {
  static const _channel = MethodChannel('beamdisc/window');

  static bool get supported => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  static bool _fullScreen = false;
  static bool get isFullScreen => _fullScreen;

  static Future<void> setFullScreen(bool on) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>('setFullScreen', on);
      _fullScreen = on;
    } on MissingPluginException {
      // This platform's runner has no fullscreen yet.
    }
  }

  /// Back to what Settings asks for (after the player's own F / F11).
  static Future<void> applySetting() async => setFullScreen(await WindowPrefs.fullScreen());
}
