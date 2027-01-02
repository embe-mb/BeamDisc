import 'dart:io' show Platform, exit;

import 'dart:ui' show AppExitType;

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

  /// Back to what Settings asks for (after the player's own F / F11). The
  /// Mobile and TV layouts are made to fill the screen: on a computer they
  /// are always fullscreen.
  static Future<void> applySetting() async {
    if (!supported) return;
    final mode = await InterfacePrefs.effective(); // the layout shown
    await setFullScreen(mode == UiMode.mobile || mode == UiMode.tv || await WindowPrefs.fullScreen());
  }

  /// Size the window to show the picture at the video's own size
  /// ([videoW] x [videoH], scaled for the screen like everything else),
  /// plus [extraW] x [extraH] device pixels of the app around the picture.
  /// The runner keeps the window on screen and leaves it alone when
  /// fullscreen or maximised (false then); [restoreSize] puts the old size
  /// back.
  static Future<bool> fitVideo(int videoW, int videoH, int extraW, int extraH) async {
    if (!supported) return true;
    try {
      return await _channel.invokeMethod<bool>('fitVideo', [videoW, videoH, extraW, extraH]) ?? true;
    } on PlatformException {
      return true; // left as it is
    } on MissingPluginException {
      return true;
    }
  }

  /// Whether the screen the window is on is in HDR now. Only asked on
  /// Windows, the one system where the picture can be (video_hole.dart).
  static Future<bool> hdrScreen() async {
    if (!Platform.isWindows) return false;
    try {
      return await _channel.invokeMethod<bool>('hdrScreen') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Open a window for the picture right under the app's, which is
  /// see-through until [closeVideo]. Returns its handle, for mpv's "wid", or
  /// null if there's none. While there is one ([videoUnder]), nothing can be
  /// drawn from the picture, such as a blur of it.
  static bool get videoUnder => _videos.isNotEmpty;
  static final _videos = <int>{};

  static Future<int?> openVideo() async {
    if (!Platform.isWindows) return null;
    try {
      final id = await _channel.invokeMethod<int>('videoOpen');
      if (id == null || id == 0) return null;
      _videos.add(id);
      return id;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Where the picture goes, in device pixels of the app's window.
  /// Numbered, because they can arrive out of order while the window is
  /// being resized.
  static Future<void> placeVideo(int x, int y, int w, int h) =>
      _channel.invokeMethod<void>('videoPlace', [x, y, w, h, ++_places]).catchError((_) {});
  static int _places = 0;

  /// Close a window [openVideo] returned, once mpv is done with it.
  static Future<void> closeVideo(int id) {
    _videos.remove(id);
    return _channel.invokeMethod<void>('videoClose', id).catchError((_) {});
  }

  static Future<void> restoreSize() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>('restoreSize');
    } on PlatformException {
      // left as it is
    } on MissingPluginException {
      // left as it is
    }
  }
}

/// Close BeamDisc: on Android like leaving with Back, elsewhere the whole
/// program (useful when it fills the screen with no window to close).
Future<void> exitBeamDisc() async {
  await AppWindow.restoreRefresh();
  if (Platform.isAndroid) {
    await SystemNavigator.pop();
    return;
  }
  try {
    await ServicesBinding.instance.exitApplication(AppExitType.required);
  } catch (_) {
    // fall through
  }
  exit(0);
}
