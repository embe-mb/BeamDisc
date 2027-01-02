// How carefully a DVD's picture is enlarged to the screen (Settings ›
// Picture › DVD picture quality).

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dev_env.dart';

enum PictureQuality {
  /// The player's plain scaling: the least work for the graphics chip.
  standard,

  /// Sharper scaling, and smooth gradients in place of visible steps.
  high,

  /// The same, after a small neural network has doubled the picture's size:
  /// it draws edges and diagonals as lines rather than as stairs.
  best;

  /// Drawn at the size it has on screen, so that the scaling is the
  /// player's and not the window's plain stretch.
  bool get atScreenSize => this != standard;
}

/// Sharpening and a layer of film grain, for DVDs and Video CDs: the grain
/// gives the eye fine detail the picture itself hasn't got.
enum FilmLook {
  off,
  light,
  strong;

  String get _shader => 'assets/shaders/film-$name.hook';
}

class QualityPrefs {
  static const _kFilm = 'video.filmLook';

  static Future<FilmLook> filmLook() async {
    final name = devEnv['BEAMDISC_FILM'] ?? (await SharedPreferences.getInstance()).getString(_kFilm);
    return FilmLook.values.where((f) => f.name == name).firstOrNull ?? FilmLook.off;
  }

  static Future<void> setFilmLook(FilmLook f) async =>
      (await SharedPreferences.getInstance()).setString(_kFilm, f.name);

  static const _k = 'video.dvdQuality';

  /// Phones and TVs start at standard: it saves the battery, and many TV
  /// sticks have little graphics power. Developer aid: BEAMDISC_QUALITY
  /// names a level to use instead of the setting.
  static Future<PictureQuality> dvd() async {
    final name = devEnv['BEAMDISC_QUALITY'] ?? (await SharedPreferences.getInstance()).getString(_k);
    return PictureQuality.values.where((q) => q.name == name).firstOrNull ??
        (Platform.isAndroid ? PictureQuality.standard : PictureQuality.high);
  }

  static Future<void> setDvd(PictureQuality q) async {
    final p = await SharedPreferences.getInstance();
    // Choosing Best again tries it afresh.
    if (q == PictureQuality.best && p.getString(_k) != q.name) await p.remove(_kLimit);
    await p.setString(_k, q.name);
  }

  static const _kLimit = 'video.neuralLimit';

  /// The pictures a second that were too many for the neural scaler on this
  /// device (null: none so far).
  static Future<double?> neuralLimit() async => (await SharedPreferences.getInstance()).getDouble(_kLimit);

  static Future<void> setNeuralLimit(double fps) async =>
      (await SharedPreferences.getInstance()).setDouble(_kLimit, fps);
}

/// mpv's options for [q], to set after the video output exists.
Map<String, String> qualityOptions(PictureQuality q) => q == PictureQuality.standard
    ? const {}
    : const {
        'scale': 'ewa_lanczossharp',
        // The colour is stored at half size and blurs under any scaler: a round
        // one here looks the same, and on a small graphics chip took longer
        // than all the rest of Best.
        'cscale': 'spline36',
        'dscale': 'mitchell',
        'correct-downscaling': 'yes',
        'linear-downscaling': 'no',
        'sigmoid-upscaling': 'yes',
        // Gentle: enough for the steps MPEG-2 leaves in skies and shadows.
        'deband': 'yes',
        'deband-iterations': '1',
        'deband-threshold': '32',
        'deband-range': '16',
        'deband-grain': '4',
        'dither-depth': '8',
      };

/// The network's size: half as large on Android, whose graphics chips are
/// weaker. Either is only run where the picture is enlarged by more than
/// 1.4 times, and never on a Blu-ray.
final _shader = 'assets/shaders/nnedi3-nns${Platform.isAndroid ? 16 : 32}-win8x4.hook';

/// What to do about the neural scaler (see [NeuralGovernor.tick]).
enum NeuralStep { none, turnOff, turnOn, remember }

/// Runs the neural scaler only where the graphics chip keeps up with it.
///
/// The work grows with the pictures shown a second: a chip can manage a
/// film's 24 and not the 60 of a deinterlaced TV recording. So what's learnt,
/// from the pictures dropped, is a rate that was too much: at that rate the
/// scaler stays off, on later discs too, and below it it's used.
class NeuralGovernor {
  /// [limit]: the rate already found to be too much on this device.
  NeuralGovernor([this.limit]) : on = limit == null;

  double? limit;

  /// Whether the scaler is (to be) in use.
  bool on;

  int? _last;
  int _settle = 1;
  int _bad = 0;
  int _under = 0;
  int _checks = 0;
  int _badChecks = 0;

  /// Called once a second of playback, with the pictures dropped so far and
  /// the video's rate after deinterlacing.
  NeuralStep tick(int drops, double fps) {
    final last = _last;
    _last = drops;
    if (last == null || drops < last || fps <= 0) return NeuralStep.none;
    // The first second after a start, a seek or a change drops some anyway.
    if (_settle > 0) {
      _settle--;
      return NeuralStep.none;
    }
    // More than were due in that second: the disc catching up after a jump,
    // not a slow graphics chip.
    if (drops - last > fps * 1.2) {
      reset();
      return NeuralStep.none;
    }
    final bad = drops - last > fps * 0.1;
    if (_checks > 0) {
      // Just turned off. If pictures are still being dropped, something else
      // was the matter: nothing to remember.
      if (bad) _badChecks++;
      return --_checks == 0 && _badChecks <= 1 ? NeuralStep.remember : NeuralStep.none;
    }
    final tooMuch = limit != null && fps >= limit! * 0.9;
    if (on) {
      _bad = bad ? _bad + 1 : 0;
      if (!tooMuch && _bad < 2) return NeuralStep.none;
      if (!tooMuch) {
        limit = fps;
        _checks = 4;
        _badChecks = 0;
      }
      on = false;
      _bad = _under = 0;
      _settle = 1;
      return NeuralStep.turnOff;
    }
    _under = tooMuch ? 0 : _under + 1;
    if (_under < 4) return NeuralStep.none;
    on = true;
    _under = 0;
    _settle = 1;
    return NeuralStep.turnOn;
  }

  /// Paused, seeking or in a menu: measure afresh from the next tick.
  void reset() {
    _last = null;
    _settle = 1;
    _bad = _under = 0;
  }
}

Future<String?> neuralScaler() => _shaderFile(_shader);

/// Null for [FilmLook.off].
Future<String?> filmShader(FilmLook f) async => f == FilmLook.off ? null : await _shaderFile(f._shader);

/// A shader as a file, which is how mpv takes it. On a computer that's the
/// one installed with the app; an APK's has to be copied out, to the app's
/// own cache folder.
Future<String?> _shaderFile(String asset) async {
  try {
    if (!Platform.isAndroid) {
      final f = File('${File(Platform.resolvedExecutable).parent.path}/data/flutter_assets/$asset');
      return f.existsSync() ? f.path.replaceAll(r'\', '/') : null;
    }
    final f = File('${Directory.systemTemp.path}/${asset.split('/').last}');
    final data = await rootBundle.load(asset);
    await f.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
    return f.path;
  } on Exception {
    return null;
  }
}

/// The size to draw a picture of shape [aspect] at, so that it covers its
/// place in [box] (logical pixels, [dpr] real ones each) pixel for pixel.
/// The leftover on each side is a whole number of pixels: half a pixel would
/// blur everything slightly. Null when there's nothing sensible to draw.
Size? screenPixels(Size box, double dpr, double aspect) {
  final bw = (box.width * dpr).round(), bh = (box.height * dpr).round();
  if (bw < 64 || bh < 64 || !aspect.isFinite || aspect <= 0) return null;
  var w = bw, h = bh;
  if (bw / bh > aspect) {
    w = (bh * aspect).round();
    if ((bw - w).isOdd) w++;
  } else {
    h = (bw / aspect).round();
    if ((bh - h).isOdd) h++;
  }
  w = w.clamp(16, bw);
  h = h.clamp(16, bh);
  // Beyond a 4K screen the extra work can't be seen.
  final over = [w / 3840, h / 2160, 1.0].reduce((a, b) => a > b ? a : b);
  return Size((w / over).roundToDouble(), (h / over).roundToDouble());
}
