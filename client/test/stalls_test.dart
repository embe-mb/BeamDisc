import 'package:beamdisc/stalls.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final t0 = DateTime(2026);
  DateTime at(int s) => t0.add(Duration(seconds: s));

  test('waits longer with every stall, up to a limit', () {
    final g = StallGuard();
    expect([for (var i = 0; i < 5; i++) g.stalled(at(10 * i), inFilm: true).wait], [3, 6, 8, 8, 8]);
  });

  test('seeks and menus keep the quick start and do not count', () {
    final g = StallGuard();
    g.seeked(at(10));
    expect(g.stalled(at(11), inFilm: true).wait, 1);
    expect(g.stalled(at(30), inFilm: false).wait, 1);
    expect(g.stalled(at(40), inFilm: true).wait, 3);
  });

  test('starts over after two minutes without a stall', () {
    final g = StallGuard();
    g.stalled(at(0), inFilm: true).wait;
    g.stalled(at(10), inFilm: true).wait;
    g.resumed(at(20));
    expect(g.stalled(at(139), inFilm: true).wait, 8);
    g.resumed(at(150));
    expect(g.stalled(at(271), inFilm: true).wait, 3);
  });

  test('tells the viewer once, as the third stall begins', () {
    final g = StallGuard();
    final told = [
      for (var i = 0; i < 5; i++)
        () {
          final tell = g.stalled(at(10 * i), inFilm: true).tell;
          g.resumed(at(10 * i + 5));
          return tell;
        }()
    ];
    expect(told, [false, false, true, false, false]);
  });

  test('tells again after five minutes of stalls', () {
    final g = StallGuard();
    final told = [
      for (var s = 0; s <= 360; s += 60)
        if (g.stalled(at(s), inFilm: true).tell) s
    ];
    // Third stall at 120 s, so again at 420 at the earliest.
    expect(told, [120]);
    expect(g.stalled(at(420), inFilm: true).tell, true);
  });

  test('counts afresh in another quality', () {
    final g = StallGuard();
    for (var i = 0; i < 3; i++) {
      g.stalled(at(10 * i), inFilm: true);
    }
    g.newQuality();
    expect([for (var i = 3; i < 6; i++) g.stalled(at(10 * i), inFilm: true).tell], [false, false, true]);
  });
}
