/// mpv options for playing discs on Android, chosen for the disc and the
/// processor.
library;

import 'dart:ffi' show Abi;

import 'api.dart' show DiscKind;
import 'refresh_match.dart' show cadenceCost;

/// Whether this is the 32-bit build: the one streaming sticks and older TV
/// boxes run, with slow processors and graphics.
bool get isArm32 => Abi.current() == Abi.androidArm;

/// Options to set after the video output exists and before the disc loads.
Map<String, String> androidVideoOptions({required DiscKind kind, required bool arm32}) => {
      // DVDs are decoded by the processor. Android's own MPEG-2 decoders
      // don't say which frames are interlaced, so nothing deinterlaced them
      // (combing on motion, half the pictures). At a DVD's size this is
      // light work. Blu-rays keep the hardware decoder: they need it.
      // Its pictures go straight to the graphics chip;
      // the copying mode, the fallback, moves each 1080p picture through
      // memory and back, which held one film frame in two for the wrong
      // number of screen refreshes, against one in four this way.
      'hwdec': kind == DiscKind.dvdVideo ? 'no' : 'mediacodec,mediacodec-copy',
      // mpv's default scaling is made for a computer's graphics: these are
      // its own "fast" profile's settings.
      if (arm32) ...{
        'scale': 'bilinear',
        'dscale': 'bilinear',
        'dither': 'no',
        'correct-downscaling': 'no',
        'linear-downscaling': 'no',
        'sigmoid-upscaling': 'no',
      },
    };

/// The display mode (from [modes], id and refresh rate) that shows [fps]
/// evenly, or null to leave the screen as it is. Phones switch between
/// their own rates without the screen going dark, so this needs no setting.
/// [prefer] (a developer aid) picks a rate outright.
int? pickAndroidMode({required double fps, required List<(int, double)> modes, double? prefer}) {
  if (prefer != null) {
    for (final m in modes) {
      if ((m.$2 - prefer).abs() < 0.5) return m.$1;
    }
    return null;
  }
  if (fps <= 0) return null;
  (int, double)? best;
  var bestCost = 1.0; // only modes that show every frame equally long
  for (final m in modes) {
    final c = cadenceCost(m.$2, fps);
    // Equal: the lower rate, which gives each frame more time to arrive.
    if (c < bestCost || (best != null && c == bestCost && m.$2 < best.$2)) {
      best = m;
      bestCost = c;
    }
  }
  return best?.$1;
}
