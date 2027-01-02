import 'dart:io';
import 'dart:ui';

import 'package:beamdisc/picture_quality.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the picture covers its place pixel for pixel', () {
    // A 4:3 film on a 16:9 screen: full height, whole pixels at the sides.
    final s = screenPixels(const Size(1920, 1080), 1, 4 / 3)!;
    expect(s, const Size(1440, 1080));
    // Bars above and below, on a scaled display.
    final w = screenPixels(const Size(1280, 800), 1.5, 16 / 9)!;
    expect(w.width, 1920);
    expect((1200 - w.height) % 2, 0);
    expect(w.height, closeTo(1080, 1));
    for (var h = 500.0; h < 560; h++) {
      final r = screenPixels(Size(1000, h), 1, 1.5)!;
      expect(r.width == 1000 || r.height == h, isTrue);
      expect((1000 - r.width) % 2, 0);
      expect((h - r.height) % 2, 0);
    }
  });

  test('never beyond 4K, and nothing for no picture', () {
    final s = screenPixels(const Size(7680, 4320), 1, 16 / 9)!;
    expect(s, const Size(3840, 2160));
    expect(screenPixels(Size.zero, 1, 16 / 9), isNull);
    expect(screenPixels(const Size(800, 600), 1, 0), isNull);
    expect(screenPixels(const Size(800, 600), 1, double.nan), isNull);
  });

  /// Ticks through [perSecond] dropped pictures, returning what happened.
  List<NeuralStep> run(NeuralGovernor g, double fps, List<int> perSecond) {
    var n = 0;
    g.reset();
    return [
      g.tick(n, fps),
      for (final d in perSecond) g.tick(n += d, fps),
    ].where((s) => s != NeuralStep.none).toList();
  }

  test('too slow for 60 pictures a second: off in seconds, remembered, still used for films', () {
    final g = NeuralGovernor();
    expect(run(g, 59.94, [17, 11, 14]), [NeuralStep.turnOff]);
    expect(run(g, 59.94, [4, 0, 0, 0, 0, 0, 0]), [NeuralStep.remember]);
    expect(g.on, isFalse);
    // The next disc, a film; then a title of it that's interlaced.
    final h = NeuralGovernor(g.limit);
    expect(h.on, isFalse);
    expect(run(h, 23.976, List.filled(8, 0)), [NeuralStep.turnOn]);
    expect(run(h, 59.94, [0, 0]), [NeuralStep.turnOff]);
    expect(run(h, 59.94, List.filled(20, 0)), isEmpty);
  });

  test('keeps up: never touched, whatever a seek or one hiccup drops', () {
    final g = NeuralGovernor();
    expect(run(g, 59.94, [30, 0, 0, 20, 0, 3, 5, 0, 20, 0]), isEmpty);
    expect(run(g, 23.976, [8, 0, 0, 2, 1, 0]), isEmpty);
    expect(g.on, isTrue);
  });

  test('a burst while the disc catches up is not a slow chip', () {
    final g = NeuralGovernor();
    expect(run(g, 23.976, [0, 300, 280, 250, 90, 0, 0, 0]), isEmpty);
    expect(g.on, isTrue);
  });

  test('pictures still dropped without it: not blamed on it for good', () {
    final g = NeuralGovernor();
    expect(run(g, 59.94, [17, 17, 17]), [NeuralStep.turnOff]);
    expect(run(g, 59.94, List.filled(8, 17)), isEmpty);
  });

  test('the film look has a shader for each strength', () {
    for (final f in FilmLook.values.skip(1)) {
      final s = File('assets/shaders/film-${f.name}.hook').readAsStringSync();
      expect(s, contains('//!HOOK SCALED'));
    }
  });

  test('standard changes nothing', () => expect(qualityOptions(PictureQuality.standard), isEmpty));
}
