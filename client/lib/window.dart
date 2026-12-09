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

  /// The refresh rates the window's monitor offers at its resolution, and
  /// the one it's at; null where that can't be changed (only Windows can).
  static Future<({int current, List<int> rates})?> refreshRates() async {
    if (!Platform.isWindows) return null;
    try {
      final m = await _channel.invokeMethod<Map<Object?, Object?>>('refreshRates');
      final cur = m?['current'], rates = m?['rates'];
      if (cur is! int || rates is! List) return null;
      return (current: cur, rates: [for (final r in rates) if (r is int) r]);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// The exact refresh rate of the window's monitor (74.973, 59.94), or
  /// null if unknown.
  static Future<double?> displayHz() async {
    if (!Platform.isWindows) return null;
    try {
      final hz = await _channel.invokeMethod<double>('displayHz');
      return hz != null && hz > 1 ? hz : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Switch the window's monitor to [hz] until [restoreRefresh] (or the app
  /// closes). Returns whether it switched.
  static Future<bool> setRefresh(int hz) async {
    if (!Platform.isWindows) return false;
    try {
      return await _channel.invokeMethod<bool>('setRefresh', hz) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<void> restoreRefresh() async {
    if (!Platform.isWindows) return;
    try {
      await _channel.invokeMethod<void>('restoreRefresh');
    } on PlatformException {
      // nothing was changed
    } on MissingPluginException {
      // nothing was changed
    }
  }

  /// Back to what Settings asks for (after the player's own F / F11).
  static Future<void> applySetting() async => setFullScreen(await WindowPrefs.fullScreen());
}
