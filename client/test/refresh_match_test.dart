import 'package:beamdisc/refresh_match.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const ntsc = 60000 / 1001, pal = 50.0, film = 24000 / 1001;

  test('Windows rate names', () {
    expect(actualHz(59), closeTo(59.94, 0.01));
    expect(actualHz(23), closeTo(23.976, 0.001));
    expect(actualHz(119), closeTo(119.88, 0.01));
    expect(actualHz(60), 60);
    expect(actualHz(75), 75);
  });

  test('a 75 Hz monitor goes to 59.94 Hz for an NTSC DVD', () {
    expect(pickRefresh(fps: ntsc, current: 75, rates: [50, 59, 60, 75]), 59);
    expect(pickRefresh(fps: ntsc, current: 75, rates: [50, 60, 75]), 60); // close enough
  });

  test('PAL at 75 Hz is a steady cadence; at 60 Hz it goes to 50', () {
    expect(pickRefresh(fps: pal, current: 75, rates: [50, 59, 60, 75]), isNull);
    expect(pickRefresh(fps: pal, current: 60, rates: [50, 59, 60, 75]), 50);
  });

  test('24p film: 3:2 at 60 Hz is fine, 75 Hz is not', () {
    expect(pickRefresh(fps: film, current: 59, rates: [50, 59, 60, 75]), isNull);
    expect(pickRefresh(fps: film, current: 75, rates: [50, 59, 60, 75]), 59);
    expect(pickRefresh(fps: film, current: 75, rates: [23, 24, 59, 60, 75]), 23); // exact beats 3:2
  });

  test('fast screens and screens with nothing better are left alone', () {
    expect(pickRefresh(fps: ntsc, current: 165, rates: [60, 120, 144, 165]), isNull);
    expect(pickRefresh(fps: ntsc, current: 75, rates: [75]), isNull);
    expect(pickRefresh(fps: ntsc, current: 59, rates: [59, 75]), isNull);
  });

  test('frames that already sit evenly on the screen', () {
    expect(fitsScreen(41708, 60), isTrue); // film, 3:2
    expect(fitsScreen(42200, 60), isTrue); // as measured, a little off
    expect(fitsScreen(41708, 120), isTrue);
    expect(fitsScreen(33367, 60), isTrue);
    expect(fitsScreen(40000, 60), isFalse); // PAL film
    expect(fitsScreen(40000, 50), isTrue);
    expect(fitsScreen(41708, 75), isFalse);
    expect(fitsScreen(16683, 60), isFalse); // every refresh: nothing to save
    expect(fitsScreen(37000, 60), isFalse); // between two
    expect(fitsScreen(0, 60), isFalse);
  });

  test('disc frame rates', () {
    expect(discFps(bluray: false, height: 480), closeTo(59.94, 0.01));
    expect(discFps(bluray: false, height: 576), 50);
    expect(discFps(bluray: false, height: 288), 50);
    expect(discFps(bluray: false, height: 240), closeTo(59.94, 0.01));
    expect(discFps(bluray: true, height: 1080, containerFps: 29.97), closeTo(59.94, 0.01));
    expect(discFps(bluray: true, height: 1080, containerFps: 23.976023), closeTo(film, 1e-9));
    expect(discFps(bluray: true, height: 1080, containerFps: 0), 0);
  });
}
