// End-to-end check of disc playback through media_kit with the patched
// libmpv, without UI. Needs a running server, so it only runs when
// BEAMDISC_SERVER is set (and BEAMDISC_LIBMPV points at libmpv-2.dll):
//
//   BEAMDISC_SERVER=127.0.0.1:18080 BEAMDISC_LIBMPV=...\libmpv-2.dll flutter test test/disc_smoke_test.dart

import 'dart:io';

import 'package:beamdisc/api.dart';
import 'package:beamdisc/disc_loader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

final _server = Platform.environment['BEAMDISC_SERVER'];
final _libmpv = Platform.environment['BEAMDISC_LIBMPV'];

Future<String?> _waitFor(NativePlayer mpv, String prop, bool Function(String) ok, Duration timeout) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    try {
      final v = await mpv.getProperty(prop);
      if (ok(v)) return v;
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  return null;
}

Future<void> _check(BeamDiscApi api, Disc disc, {required bool expectMenu}) async {
  if (disc.encrypted) {
    // ignore: avoid_print
    print('${disc.kind.label.padRight(8)} ${disc.title}: flagged encrypted by the server, not played');
    return;
  }
  final player = Player(configuration: PlayerConfiguration(logLevel: Platform.environment['BEAMDISC_MPVLOG'] == null ? MPVLogLevel.warn : MPVLogLevel.v));
  final mpv = player.platform as NativePlayer;
  final errors = <String>[];
  final sub = player.stream.error.listen(errors.add);
  final logSub = player.stream.log.listen((l) {
    // ignore: avoid_print
    if (Platform.environment['BEAMDISC_MPVLOG'] != null) print('  [${l.prefix}] ${l.level}: ${l.text.trim()}');
  });
  try {
    await mpv.setProperty('ao', 'null');
    await mpv.setProperty('disc-menu', 'yes');
    // Without a video widget media_kit turns video off; decode it anyway.
    await mpv.setProperty('vid', 'auto');
    await mpv.setProperty('vo', 'null');
    final t0 = DateTime.now();
    await loadDisc(mpv, api.imageUrl(disc), api.authHeaders);

    // DVDs: go to the menu the way the app does ("Go straight to the menu").
    // Blu-ray menus come up by themselves.
    if (disc.kind == DiscKind.dvdVideo && !await skipToDvdMenu(mpv)) {
      // Some DVDs have no menu, or forbid jumping to it: the app tells the
      // user and keeps playing. Check that it does keep playing.
      final t1 = double.tryParse(await mpv.getProperty('time-pos')) ?? -1;
      await Future<void>.delayed(const Duration(seconds: 3));
      final t2 = double.tryParse(await mpv.getProperty('time-pos')) ?? -1;
      // ignore: avoid_print
      print('${disc.kind.label.padRight(8)} ${disc.title}: menu not reachable (none, or the disc forbids it); '
          'playing on, time ${t1.toStringAsFixed(1)} -> ${t2.toStringAsFixed(1)}');
      expect(t2, greaterThan(t1), reason: "playback should go on when the menu can't be reached");
      return;
    }
    final menu = await _waitFor(mpv, 'disc-menu-active', (v) => v == 'yes', const Duration(seconds: 60));
    final tMenu = DateTime.now().difference(t0);
    final editions = await mpv.getProperty('editions');
    final video = await _waitFor(mpv, 'video-params/w', (v) => v.isNotEmpty && v != '0', const Duration(seconds: 20));
    // ignore: avoid_print
    print('${disc.kind.label.padRight(8)} ${disc.title}: menu ${menu == 'yes' ? 'shown after ${tMenu.inMilliseconds} ms' : 'NOT shown'}'
        ', titles=$editions, video width=$video, errors=$errors');
    expect(video, isNotNull, reason: 'no video decoded');
    if (expectMenu) {
      expect(menu, 'yes');
      // Drive the menu like the remote does: these must be accepted by mpv.
      for (final a in ['down', 'up', 'right', 'left']) {
        await mpv.command(['discnav', a]);
      }
      await mpv.command(['discnav', 'mouse-move', '0.5000', '0.5000']);
      await mpv.command(['discnav', 'select']);
      // Whatever the selection started must keep playing, even if a decoder
      // complained about the cut (those are reported, not fatal).
      await Future<void>.delayed(const Duration(seconds: 4));
      final t1 = double.tryParse(await mpv.getProperty('time-pos')) ?? -1;
      await Future<void>.delayed(const Duration(seconds: 3));
      final t2 = double.tryParse(await mpv.getProperty('time-pos')) ?? -1;
      final idle = await mpv.getProperty('idle-active');
      final menuNow = await mpv.getProperty('disc-menu-active');
      // ignore: avoid_print
      print('         after select: idle=$idle, menu=$menuNow, time ${t1.toStringAsFixed(1)} -> ${t2.toStringAsFixed(1)}'
          ', decoder errors so far=${errors.length}${errors.isEmpty ? '' : ' (${errors.toSet().join('; ')})'}');
      expect(idle, 'no', reason: 'playback stopped after selecting a menu item');
      expect(t2 > t1 || menuNow == 'yes', isTrue, reason: 'playback stalled after selecting a menu item');
      await mpv.command(['discnav', 'menu']);
      final back = await _waitFor(mpv, 'disc-menu-active', (v) => v == 'yes', const Duration(seconds: 30));
      // ignore: avoid_print
      print('         after select + "menu": menu active again = ${back == 'yes'}');
    }
  } finally {
    await sub.cancel();
    await logSub.cancel();
    await player.dispose();
  }
}

void main() {
  final skip = _server == null || _libmpv == null ? 'set BEAMDISC_SERVER and BEAMDISC_LIBMPV to run' : null;

  setUpAll(() {
    if (skip == null) MediaKit.ensureInitialized(libmpv: _libmpv);
  });

  test('discs play with menus through the API', () async {
    final api = BeamDiscApi(BeamDiscApi.parseAddress(_server!), Platform.environment['BEAMDISC_TOKEN']);
    final discs = await api.discs();
    Disc pick(bool Function(Disc) f) => discs.firstWhere(f);
    // BEAMDISC_ONLY=<text>: test only the discs whose title contains it.
    final only = Platform.environment['BEAMDISC_ONLY'];
    if (only != null && only.isNotEmpty) {
      for (final d in discs.where((d) => d.title.toLowerCase().contains(only.toLowerCase()))) {
        await _check(api, d, expectMenu: true);
      }
      api.close();
      return;
    }
    // A DVD folder, a DVD .iso, a Blu-ray folder (BD-J) and a Blu-ray .iso.
    await _check(api, pick((d) => d.path == 'DVD_FOLDER_TEST'), expectMenu: true);
    await _check(api, pick((d) => d.kind == DiscKind.dvdVideo && !d.isFolder), expectMenu: true);
    await _check(api, pick((d) => d.kind == DiscKind.bluray && d.isFolder), expectMenu: true);
    await _check(api, pick((d) => d.kind == DiscKind.bluray && !d.isFolder), expectMenu: true);
    // More DVDs: menus differ a lot from disc to disc.
    final more = discs.where((d) => d.kind == DiscKind.dvdVideo && !d.isFolder && !d.encrypted).skip(1).take(10);
    for (final d in more) {
      await _check(api, d, expectMenu: true);
    }
    api.close();
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));
}
