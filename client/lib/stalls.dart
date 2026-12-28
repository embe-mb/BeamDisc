/// What to do when the film stops to wait for the network.
///
/// mpv goes on as soon as it has one second again. When the connection is
/// slower than the film, that means a stop every few seconds: waiting longer
/// gives fewer, longer ones. Only stops in the middle of the film count: after
/// a seek or in a menu, a quick start matters more.
class StallGuard {
  /// Seconds of film to wait for normally (mpv's own default).
  static const normalWait = 1;

  /// After the first, second and later stalls. The player holds 128 MiB,
  /// about 10 s of the busiest 4K film: it must never wait for more than that.
  static const _waits = [3, 6, 8];

  /// Playing this long without a stall starts over.
  static const _forget = Duration(minutes: 2);

  /// A wait this soon after a seek belongs to the seek.
  static const _afterSeek = Duration(seconds: 2);

  /// The stops go on: say it again after this long.
  static const _tellAgain = Duration(minutes: 5);

  DateTime? _lastSeek, _lastStall, _told;
  int _stalls = 0;

  /// A seek started or finished.
  void seeked(DateTime now) => _lastSeek = now;

  /// Playback stopped to wait. The seconds of film to wait for, and whether to
  /// tell the viewer why: on the third stall, and every few minutes after that.
  ({int wait, bool tell}) stalled(DateTime now, {required bool inFilm}) {
    final seek = _lastSeek;
    if (!inFilm || (seek != null && now.difference(seek) < _afterSeek)) return (wait: normalWait, tell: false);
    final last = _lastStall;
    if (last != null && now.difference(last) > _forget) _stalls = 0;
    _lastStall = now;
    _stalls++;
    final told = _told;
    final tell = _stalls >= _waits.length && (told == null || now.difference(told) >= _tellAgain);
    if (tell) _told = now;
    return (wait: _waits[(_stalls > _waits.length ? _waits.length : _stalls) - 1], tell: tell);
  }

  /// The film goes on in another quality: what was counted says nothing about it.
  void newQuality() {
    _stalls = 0;
    _lastStall = _told = null;
  }

  /// Playback goes on.
  void resumed(DateTime now) {
    if (_lastStall != null) _lastStall = now;
  }
}

const slowConnectionText = 'The connection is too slow for this disc, so it stops to load.';
