import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'dev_env.dart';

/// The Java that comes with BeamDisc (build/build_jre.sh, and build/android/java
/// for Android), or null: a build of one's own may not have it.
Future<String?> bundledJava() async {
  if (Platform.isAndroid) {
    try {
      final java = await const MethodChannel('app.beamdisc.beamdisc/android_tv').invokeMethod<String>('discJava');
      if (java != null) _tellNativeCode(java);
      return java;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
  if (!Platform.isWindows && !Platform.isLinux) return null;
  final app = File(Platform.resolvedExecutable).parent.path;
  final dir = Directory(Platform.isWindows ? '$app\\jre' : '$app/lib/jre');
  return dir.existsSync() ? dir.path : null;
}

/// DiscJava.kt has put these in the environment. On an x86 device that runs this
/// ARM build by translation, though, ARM code has an environment of its own.
void _tellNativeCode(String java) {
  final root = File(java).parent; // <the app's data>/no_backup/discjava
  final data = root.parent.parent.path;
  final setenv = DynamicLibrary.process().lookupFunction<Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Int32),
      int Function(Pointer<Utf8>, Pointer<Utf8>, int)>('setenv');
  final options = devEnv['BEAMDISC_JAVA_OPTIONS'];
  using((a) {
    for (final e in {
      'JAVA_HOME': java,
      'LIBBLURAY_CP': '${root.path}/jars/',
      'HOME': '$data/files',
      'XDG_CACHE_HOME': '$data/cache',
      'XDG_DATA_HOME': '$data/files/data',
      if (options != null) 'JAVA_TOOL_OPTIONS': options,
    }.entries) {
      setenv(e.key.toNativeUtf8(allocator: a), e.value.toNativeUtf8(allocator: a), 1);
    }
  });
}

/// Load a disc image into mpv.
///
/// media_kit's Player.open() hands mpv a temporary playlist file that holds
/// the URL. mpv's disc support (with the BeamDisc patch) refuses to start
/// disc playback from a playlist entry: a playlist is untrusted input and
/// must not be able to open discs by itself. So the image is loaded with
/// "loadfile", which mpv treats as the user's own request.
///
/// [start]: play from there. (Not with mpv's own "start" setting: media_kit
/// resets that one while the disc loads.)
Future<void> loadDisc(NativePlayer mpv, String url, Map<String, String> headers, {Duration? start}) async {
  // Each header is added as a single list item, so a value containing a
  // comma can't be split into a second header.
  await mpv.command(['change-list', 'http-header-fields', 'clr', '']);
  for (final h in headers.entries) {
    final line = '${h.key}: ${h.value}';
    if (line.contains('\r') || line.contains('\n')) {
      throw ArgumentError('header contains a line break');
    }
    await mpv.command(['change-list', 'http-header-fields', 'append', line]);
  }
  await mpv.command([
    'loadfile', url, 'replace', //
    if (start != null) ...['-1', 'start=${(start.inMilliseconds / 1000).toStringAsFixed(3)}'],
  ]);
  await mpv.setProperty('pause', 'no');
}

Future<String?> _prop(NativePlayer mpv, String name) async {
  try {
    return await mpv.getProperty(name);
  } catch (_) {
    return null; // not available (yet)
  }
}

/// Poll an mpv property until [ok] accepts it or [timeout] passes. With
/// [orMissing], one that isn't available counts too.
Future<bool> waitForProperty(NativePlayer mpv, String name, bool Function(String) ok, Duration timeout,
    {bool Function()? cancelled, bool orMissing = false}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end) && !(cancelled?.call() ?? false)) {
    final v = await _prop(mpv, name);
    if (v == null ? orMissing : ok(v)) return true;
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
  return false;
}

/// Send one menu jump and report whether the disc went to a menu. A menu
/// often plays an intro before its buttons appear, and a DVD can play its
/// warnings from a menu section: so success is buttons showing, or the
/// disc moving into a menu section from outside one, or (already in one)
/// moving to another. Never sent twice: a second jump restarts the intro.
///
/// A disc can take the jump at once and still need a few seconds for it, going
/// through another title on the way. Its title changes right after the command
/// then: it's given time, and another jump would send it back to its start.
Future<bool> _menuJump(NativePlayer mpv, String cmd, Duration wait, bool Function()? cancelled) async {
  final wasMenu = await _prop(mpv, 'disc-menu-active') == 'yes';
  final edition = await _prop(mpv, 'current-edition');
  final start = await _prop(mpv, 'time-pos');
  await mpv.command(['discnav', cmd]);
  var end = DateTime.now().add(wait);
  bool? moving;
  while (DateTime.now().isBefore(end) && !(cancelled?.call() ?? false)) {
    await Future<void>.delayed(const Duration(milliseconds: 150));
    if (moving == null) {
      moving = await _prop(mpv, 'current-edition') != edition;
      if (moving) end = DateTime.now().add(const Duration(seconds: 6));
    }
    if (await _prop(mpv, 'disc-menu-buttons') == 'yes') return true;
    final menu = await _prop(mpv, 'disc-menu-active') == 'yes';
    if (menu && !wasMenu) return true;
    if (menu && wasMenu) {
      // Same section, playback restarted or a different section: it moved.
      if (await _prop(mpv, 'current-edition') != edition) return true;
      final t = double.tryParse(await _prop(mpv, 'time-pos') ?? '');
      final t0 = double.tryParse(start ?? '');
      if (t != null && t0 != null && t + 0.5 < t0) return true;
    }
  }
  return moving ?? false;
}

/// Skip whatever a DVD plays first (warnings, trailers, intros) and go to
/// its menu: the title menu if it has one, otherwise the root menu of the
/// part that's playing. Returns false if the disc never allowed it.
Future<bool> skipToDvdMenu(NativePlayer mpv, {bool Function()? cancelled}) async {
  // Wait until the disc is really playing: a menu jump sent before the
  // DVD's virtual machine has started is dropped. (The demuxer's track list
  // exists from then on, whether or not video is being decoded.) Opening a
  // disc over a slow connection can take most of a minute.
  if (!await waitForProperty(mpv, 'current-edition', (v) => v.isNotEmpty, const Duration(minutes: 4),
      cancelled: cancelled)) {
    return false;
  }
  await waitForProperty(mpv, 'time-pos', (v) => v.isNotEmpty, const Duration(seconds: 10), cancelled: cancelled);
  // Some discs block menu jumps while their opening plays (the warning
  // screens): wait for the disc to allow them instead of sending blind.
  final end = DateTime.now().add(const Duration(seconds: 30));
  while (DateTime.now().isBefore(end) && !(cancelled?.call() ?? false)) {
    if (await _prop(mpv, 'disc-menu-buttons') == 'yes') return true;
    if (await _prop(mpv, 'disc-menu-call-allowed') == 'no') {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      continue;
    }
    for (final menu in ['title-menu', 'menu']) {
      if (await _menuJump(mpv, menu, const Duration(milliseconds: 1500), cancelled)) return true;
    }
  }
  return false;
}

/// Skip button: jump to the disc's menu once. False if the disc refused.
Future<bool> jumpToMenu(NativePlayer mpv, {required bool bluray, bool Function()? cancelled}) async {
  for (final menu in bluray ? ['menu'] : ['title-menu', 'menu']) {
    if (await _menuJump(mpv, menu, Duration(milliseconds: bluray ? 4000 : 1500), cancelled)) return true;
  }
  return false;
}
