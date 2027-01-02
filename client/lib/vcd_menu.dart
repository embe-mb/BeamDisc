/// A Video CD's menus (Playback Control).
///
/// The disc has a small program: a list of steps that each play something and
/// then lead on, or show a picture and wait for a number. The server reads it
/// from the disc; [VcdMenu] runs it. Nothing here knows about the player: it
/// is told what to play, and tells when that has ended.
library;

import 'dart:async';

/// Where a step leads "as what's playing": the choice is the entry point (or
/// track) that is on, counted from the first.
const vcdSame = -2;

enum VcdKind { play, select, end }

class VcdStep {
  VcdStep.fromJson(Map<String, dynamic> j)
      : kind = switch (j['kind']) { 'play' => VcdKind.play, 'select' => VcdKind.select, _ => VcdKind.end },
        items = [for (final i in j['items'] as List? ?? [j['item'] ?? 0]) i as int],
        prev = j['prev'] as int?,
        next = j['next'] as int?,
        back = j['back'] as int?,
        fallback = j['default'] as int?,
        timeout = j['timeout'] as int?,
        time = (j['time'] as num? ?? 0).toDouble(),
        wait = j['wait'] as int? ?? 0,
        loop = j['loop'] as int? ?? 1,
        first = j['first'] as int? ?? 1,
        choices = [for (final c in j['choices'] as List? ?? const []) c as int?],
        areas = [
          for (final a in j['areas'] as List? ?? const [])
            [for (final n in a as List) (n as num) / 255],
        ];

  final VcdKind kind;

  /// What it plays, in order; a selection shows one.
  final List<int> items;

  /// The steps its buttons lead to; null: the button does nothing.
  final int? prev, next, back, fallback, timeout;

  /// Play each item this long, in seconds; 0: to its end.
  final double time;

  /// Seconds to wait once everything has played; below 0: for ever.
  final int wait;

  /// How often a selection plays its item; 0: over and over.
  final int loop;

  /// The number of the first of [choices].
  final int first;
  final List<int?> choices;

  /// Left, top, right, bottom on the picture (0 to 1), for a mouse: previous,
  /// next, back and default, then the choices. Empty: the disc has none.
  final List<List<double>> areas;

  /// The numbers that lead somewhere.
  Iterable<int> get numbers => [
        for (var i = 0; i < choices.length; i++)
          if (choices[i] != null) first + i,
      ];
}

/// Something the disc plays by number: a track (2 to 99), a track from an
/// entry point on (100 to 599), or a picture or clip (1000 and up).
class VcdItem {
  const VcdItem({this.at, this.still = false});

  /// Where it starts in the whole film; null: not part of it.
  final Duration? at;
  final bool still;
}

class VcdProgram {
  VcdProgram.fromJson(Map<String, dynamic> j)
      : start = j['start'] as int,
        steps = {
          for (final e in (j['lists'] as Map).entries)
            int.parse(e.key as String): VcdStep.fromJson((e.value as Map).cast()),
        },
        items = {
          for (final e in (j['items'] as Map).entries)
            int.parse(e.key as String): VcdItem(
                at: switch ((e.value as Map)['at']) {
                  final num s => Duration(milliseconds: (s * 1000).round()),
                  _ => null,
                },
                still: (e.value as Map)['still'] == true),
        },
        length = Duration(milliseconds: ((j['seconds'] as num? ?? 0) * 1000).round());

  final int start;
  final Map<int, VcdStep> steps;
  final Map<int, VcdItem> items;

  /// The whole film.
  final Duration length;

  /// There's something to choose. Many discs only have a list of their films
  /// to play in order.
  bool get hasMenu => steps.values.any((s) => s.kind == VcdKind.select && s.numbers.isNotEmpty);
}

class VcdMenu {
  VcdMenu(this.program, {required this.play, required this.replay, required this.finished, this.position});

  final VcdProgram program;

  /// Play this item from its start; its last picture stays on.
  final void Function(int item) play;

  /// Play what's on again.
  final void Function() replay;

  /// The disc has nothing more to play.
  final void Function() finished;

  /// How far into the item it is.
  final Duration Function()? position;

  VcdStep? _step;
  int _index = 0, _played = 0;
  int? _lastMenu;
  Timer? _timer;

  VcdStep? get step => _step;

  /// The item that's on.
  int item = 0;

  /// It shows a menu: a picture or a short clip with something to choose. (Some
  /// karaoke discs take a number during the songs too: those aren't menus.)
  bool get onMenu => _isMenu(_step, item);

  bool _isMenu(VcdStep? s, int item) =>
      s?.kind == VcdKind.select && s!.numbers.isNotEmpty && lengthOf(item) < const Duration(minutes: 1);

  /// How long an item is, when it's part of the film; the rest are pictures and
  /// clips of a few seconds.
  Duration lengthOf(int item) {
    final at = program.items[item]?.at;
    if (at == null) return Duration.zero;
    var end = program.length;
    for (final e in program.items.entries) {
      final x = e.value.at;
      if (e.key < 100 && x != null && x > at && x < end) end = x;
    }
    return end - at;
  }

  void start() => _go(program.start);
  void stop() => _timer?.cancel();

  bool _to(int? at) {
    if (at == null || !program.steps.containsKey(at)) return false;
    _go(at);
    return true;
  }

  void _go(int at) {
    // A faulty disc could lead round in circles without playing anything.
    for (var i = 0; i < 100; i++) {
      _timer?.cancel();
      final s = program.steps[at]!;
      _step = s;
      _index = _played = 0;
      if (s.kind == VcdKind.end) return finished();
      if (_playFrom(0)) {
        if (onMenu) _lastMenu = at;
        return;
      }
      // Nothing to play: a selection waits over the picture before it.
      if (s.kind == VcdKind.select) return _wait();
      final next = s.next ?? s.back;
      if (next == null || !program.steps.containsKey(next)) return finished();
      at = next;
    }
    finished();
  }

  /// Play the step's first item from [i] on that the disc has.
  bool _playFrom(int i) {
    final s = _step!;
    while (i < s.items.length && !program.items.containsKey(s.items[i])) {
      i++;
    }
    if (i >= s.items.length) return false;
    _index = i;
    item = s.items[i];
    play(item);
    _limit();
    return true;
  }

  void _limit() {
    final s = _step!;
    if (s.time > 0) _timer = Timer(Duration(milliseconds: (s.time * 1000).round()), itemEnded);
  }

  /// What was playing has reached its end.
  void itemEnded() {
    final s = _step;
    if (s == null || s.kind == VcdKind.end) return;
    _timer?.cancel();
    if (s.kind == VcdKind.select) {
      _played++;
      final still = program.items[item]?.still ?? false;
      if (!still && (s.loop == 0 || _played < s.loop)) return replay();
    } else if (_playFrom(_index + 1)) {
      return;
    }
    _wait();
  }

  void _wait() {
    final s = _step!;
    if (s.wait < 0) return;
    void on() {
      if (!identical(_step, s)) return;
      if (s.kind == VcdKind.select) {
        _to(_same(s.timeout));
      } else if (!_to(s.next) && !_to(s.back)) {
        finished();
      }
    }

    // Never at once from inside a step: this may be its first moment.
    _timer = Timer(Duration(seconds: s.wait), on);
  }

  /// See [vcdSame].
  int? _same(int? at) {
    if (at != vcdSame) return at;
    final s = _step!;
    final here = (program.items[item]?.at ?? Duration.zero) + (position?.call() ?? Duration.zero);
    // The entry points of the track that's on, or else the tracks.
    final points = [
      for (final e in program.items.entries)
        if (e.value.at != null && (item >= 100 || item < 2 ? e.key >= 100 && e.key < 600 : e.key < 100)) e,
    ]..sort((a, b) => a.key.compareTo(b.key));
    final i = points.lastIndexWhere((e) => e.value.at! <= here);
    return i >= 0 && i < s.choices.length ? s.choices[i] : null;
  }

  // ---- the buttons: each says whether the disc has something for it ----------

  bool get canNext => _step?.next != null || _inList(1) != null;
  bool get canPrevious => _step?.prev != null || _inList(-1) != null;
  bool get canBack => _step?.back != null;

  /// Within a list of several films first, then on to the next step.
  bool next() => _skip(1) || _to(_step?.next);
  bool previous() => _skip(-1) || _to(_step?.prev);

  /// The place in the step's list of the next thing (or the one before) that
  /// the disc has.
  int? _inList(int by) {
    final s = _step;
    if (s == null || s.kind != VcdKind.play) return null;
    for (var i = _index + by; i >= 0 && i < s.items.length; i += by) {
      if (program.items.containsKey(s.items[i])) return i;
    }
    return null;
  }

  bool _skip(int by) {
    final i = _inList(by);
    if (i == null) return false;
    _timer?.cancel();
    return _playFrom(i);
  }
  bool back() => _to(_step?.back);

  /// Enter: what the disc does when nothing is chosen.
  bool enter() => _step != null && _to(_same(_step!.fallback));

  bool number(int n) {
    final s = _step;
    if (s == null || n < s.first || n - s.first >= s.choices.length) return false;
    return _to(s.choices[n - s.first]);
  }

  /// [typed] can go on: a longer number that starts with it leads somewhere.
  bool more(String typed) =>
      _step?.numbers.any((n) => '$n'.length > typed.length && '$n'.startsWith(typed)) ?? false;

  /// To the menu: where Return leads if that's one (some discs show a title
  /// first that also takes numbers), the last one shown, or the disc's first.
  bool menu() {
    final up = _step?.back;
    if (up != null && _isMenu(program.steps[up], program.steps[up]?.items.first ?? 0)) return _to(up);
    if (_lastMenu != null) return _to(_lastMenu);
    final seen = <int>{};
    final todo = [program.start];
    for (var i = 0; i < todo.length; i++) {
      final s = program.steps[todo[i]];
      if (s == null || !seen.add(todo[i])) continue;
      if (_isMenu(s, s.items.first)) return _to(todo[i]);
      todo.addAll([s.next, s.timeout, s.back, s.fallback].whereType<int>());
    }
    return false;
  }

  /// A click on the picture, 0 to 1 across and down.
  bool click(double x, double y) {
    final s = _step;
    if (s == null) return false;
    // The choices first: some discs give Previous or Next the whole picture.
    for (final i in [for (var i = 4; i < s.areas.length; i++) i, 0, 1, 2, 3]) {
      if (i >= s.areas.length) continue;
      final a = s.areas[i];
      if (a[2] <= a[0] || a[3] <= a[1] || x < a[0] || x > a[2] || y < a[1] || y > a[3]) continue;
      return switch (i) { 0 => previous(), 1 => next(), 2 => back(), 3 => enter(), _ => number(s.first + i - 4) };
    }
    return false;
  }
}
