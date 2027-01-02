import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

/// The clicks and chimes of a disc's menu, played over whatever the disc
/// itself is playing, which can be nothing. A player of their own does it: one
/// that's there only once a disc has asked for a sound.
class MenuSounds {
  Player? _player;
  bool _gone = false;
  String _last = '';

  /// mpv's "disc-sound": "number:WAV file in base64".
  Future<void> fromDisc(String value, {required double volume, required bool muted}) async {
    final wav = soundOf(value);
    if (wav == null || value == _last) return;
    _last = value;
    await play(wav, volume: volume, muted: muted);
  }

  @visibleForTesting
  static Uint8List? soundOf(String value) {
    final at = value.indexOf(':');
    if (at < 1) return null;
    try {
      final b = base64Decode(value.substring(at + 1));
      return b.length > 44 ? b : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> play(Uint8List wav, {required double volume, required bool muted}) async {
    if (_gone || muted || volume <= 0) return;
    try {
      var p = _player;
      if (p == null) {
        p = _player = Player(configuration: const PlayerConfiguration(title: 'BeamDisc', logLevel: MPVLogLevel.error));
        final m = p.platform as NativePlayer;
        // Heard as soon as the button moves.
        await m.setProperty('audio-buffer', '0.05');
        await m.setProperty('vid', 'no');
      }
      if (_gone) return;
      await p.setVolume(volume);
      await p.open(await Media.memory(wav));
    } catch (e) {
      debugPrint('menu sound: $e');
    }
  }

  Future<void> dispose() async {
    _gone = true;
    await _player?.dispose();
    _player = null;
  }
}
