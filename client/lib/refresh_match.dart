/// Picks a refresh rate for the monitor that shows a disc's frames evenly.
///
/// A 29.97 or 59.94 fps NTSC disc on a 75 Hz screen holds its frames for
/// 1, 1, 1 then 2 refreshes: motion stutters. At 59.94 Hz every frame
/// lasts the same time. Screens at 100 Hz and above refresh so often that
/// the unevenness is too small to see, so they're left alone.
library;

/// The real rate of a mode as Windows lists it: "59" is 59.94 Hz, "23" is
/// 23.976 Hz.
double actualHz(int listed) {
  final up = listed + 1;
  if (up % 24 == 0 || up % 30 == 0) return up * 1000 / 1001;
  return listed.toDouble();
}

/// How evenly [hz] shows [fps]: under 1 when every frame lasts the same
/// time (less the closer the match: 59.94 Hz beats 60 for 59.94 fps), 1 to
/// 2 for a steady 3:2 cadence (24p at 60 Hz, as on a TV), more for an
/// uneven one (higher still for slower screens, whose refreshes are longer).
double cadenceCost(double hz, double fps) {
  final r = hz / fps;
  if (r < 0.99) return 100; // fewer refreshes than frames: frames dropped
  final whole = (r - r.round()).abs() / r;
  if (whole < 0.003) return whole;
  final half = (r * 2 - (r * 2).round()).abs() / (r * 2);
  if (half < 0.003) return 1 + half;
  return 2 + 1000 / hz;
}

/// Whether frames that come [gap] microseconds apart (measured, so not
/// exactly) already sit evenly on a [hz] screen: each for the same number of
/// refreshes, or 3:2. At least two refreshes each: with fewer there is
/// nothing to save.
bool fitsScreen(double gap, double hz) {
  if (gap <= 0 || hz <= 0) return false;
  final seen = 1e6 / gap;
  const film = [24000 / 1001, 25.0, 30000 / 1001];
  final fps = film.reduce((a, b) => (b - seen).abs() < (a - seen).abs() ? b : a);
  return (fps - seen).abs() / fps < 0.02 && hz / fps > 1.9 && cadenceCost(hz, fps) < 2;
}

/// The rate to switch to, or null to leave the screen as it is.
int? pickRefresh({required double fps, required int current, required List<int> rates}) {
  if (fps <= 0 || current <= 0) return null;
  final now = cadenceCost(actualHz(current), fps);
  if (now < 2 || current >= 100) return null;
  int? best;
  var bestCost = now;
  for (final r in rates) {
    final c = cadenceCost(actualHz(r), fps);
    final closer = best != null && c == bestCost && (r - current).abs() < (best - current).abs();
    if (c < bestCost || closer) {
      best = r;
      bestCost = c;
    }
  }
  return best;
}

/// The rate a disc's pictures reach the screen at: NTSC discs 59.94 and
/// PAL discs 50 (interlaced video is deinterlaced to one picture per field,
/// and film on a DVD is paced the same way); 24p Blu-rays at 23.976 or 24.
double discFps({required bool bluray, required int height, double? containerFps}) {
  // 288 lines: the half-height PAL picture some DVDs use for extras.
  if (!bluray) return height == 576 || height == 288 ? 50 : 60000 / 1001;
  final f = containerFps ?? 0;
  if (f <= 0) return 0;
  // Snap to the standard rate it is, fields for the 25 and 30 fps ones.
  const known = [
    (24000 / 1001, 24000 / 1001), (24.0, 24.0), (25.0, 50.0), (30000 / 1001, 60000 / 1001),
    (30.0, 60.0), (50.0, 50.0), (60000 / 1001, 60000 / 1001), (60.0, 60.0),
  ];
  return known.reduce((a, b) => (b.$1 - f).abs() < (a.$1 - f).abs() ? b : a).$2;
}
