import 'package:media_kit/media_kit.dart';

/// Load a disc image into mpv.
///
/// media_kit's Player.open() hands mpv a temporary playlist file that holds
/// the URL. mpv's disc support (with the BeamDisc patch) refuses to start
/// disc playback from a playlist entry: a playlist is untrusted input and
/// must not be able to open discs by itself. So the image is loaded with
/// "loadfile", which mpv treats as the user's own request.
Future<void> loadDisc(NativePlayer mpv, String url, Map<String, String> headers) async {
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
  await mpv.command(['loadfile', url, 'replace']);
  await mpv.setProperty('pause', 'no');
}

Future<String?> _prop(NativePlayer mpv, String name) async {
  try {
    return await mpv.getProperty(name);
  } catch (_) {
    return null; // not available (yet)
  }
}

/// Poll an mpv property until [ok] accepts it or [timeout] passes.
Future<bool> waitForProperty(NativePlayer mpv, String name, bool Function(String) ok, Duration timeout,
    {bool Function()? cancelled}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end) && !(cancelled?.call() ?? false)) {
    final v = await _prop(mpv, name);
    if (v != null && ok(v)) return true;
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
  return false;
}

/// Send one menu jump and report whether the disc went to a menu. A menu
/// often plays an intro before its buttons appear, and a DVD can play its
/// warnings from a menu section: so success is buttons showing, or the
/// disc moving into a menu section from outside one, or (already in one)
/// moving to another. Never sent twice: a second jump restarts the intro.
Future<bool> _menuJump(NativePlayer mpv, String cmd, Duration wait, bool Function()? cancelled) async {
  final wasMenu = await _prop(mpv, 'disc-menu-active') == 'yes';
  final edition = await _prop(mpv, 'current-edition');
  final start = await _prop(mpv, 'time-pos');
  await mpv.command(['discnav', cmd]);
  final end = DateTime.now().add(wait);
  while (DateTime.now().isBefore(end) && !(cancelled?.call() ?? false)) {
    await Future<void>.delayed(const Duration(milliseconds: 150));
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
  return false;
}

/// Skip whatever a DVD plays first (warnings, trailers, intros) and go to
/// its menu: the title menu if it has one, otherwise the root menu of the
/// part that's playing. Returns false if the disc never allowed it.
Future<bool> skipToDvdMenu(NativePlayer mpv, {bool Function()? cancelled}) async {
  // Wait until the disc is really playing: a menu jump sent before the
  // DVD's virtual machine has started is dropped. (The demuxer's track list
  // exists from then on, whether or not video is being decoded.)
  if (!await waitForProperty(mpv, 'current-edition', (v) => v.isNotEmpty, const Duration(seconds: 30),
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
