/// What happens when on an HD DVD's page: its <timing> sections.
///
/// A par runs its children together, a seq one after another; a cue does
/// something to elements for a while. Each begins and ends at a time or when
/// an expression comes true. What has begun on an expression can begin again
/// once it has ended and the expression has been false in between.
library;

import 'dom.dart';
import 'xpath.dart';

/// Seconds in '300ms', '1.5s', '2f' or 'HH:MM:SS:FF' (60 frames a second).
double? hdTime(String s, [double base = 60]) {
  s = s.trim();
  final m = RegExp(r'^(\d+(?:\.\d+)?)(ms|s|f|min|h)$').firstMatch(s);
  if (m != null) {
    final v = double.parse(m[1]!);
    return switch (m[2]) { 'ms' => v / 1000, 's' => v, 'f' => v / base, 'min' => v * 60, _ => v * 3600 };
  }
  final p = s.split(':').map(int.tryParse).toList();
  if (p.length < 3 || p.length > 4 || p.any((x) => x == null || x < 0)) return null;
  final q = p.length == 3 ? [0, ...p] : p;
  return q[0]! * 3600.0 + q[1]! * 60 + q[2]! + q[3]! / base;
}

String hdTimeText(double s, [int base = 60]) {
  final f = (s * base + 0.001).floor().clamp(0, 99 * 3600 * base);
  String two(int n) => n.toString().padLeft(2, '0');
  final sec = f ~/ base;
  return '${two(sec ~/ 3600)}:${two(sec ~/ 60 % 60)}:${two(sec % 60)}:${two(f % base)}';
}

class HdCueEvent {
  HdCueEvent(this.name, this.targets, this.params);
  final String name;
  final List<HdNode> targets;
  final Map<String, String> params;
}

class _Act {
  _Act(this.node, this.props, this.sum, this.steps);
  final HdNode node; // set, animate or event
  final Map<String, List<String>> props;
  final bool sum, steps;
}

class _Time {
  _Time(this.node, this.kind);
  final HdNode node;
  final String kind;
  final List<_Time> children = [];
  final List<_Act> acts = [];
  double? beginAt, endAt, dur;
  XPath? beginIf, endIf, select;
  bool hold = false, never = false;

  bool active = false, frozen = false, done = false, held = false;
  double start = 0, stopped = 0, began = 0;
  int at = 0;
  List<HdNode> targets = const [];

  // The last answers, and what they were worked out from.
  int beginRev = -1, endRev = -1;
  Object? beginWas, endWas;
}

/// What the page does with what its timing decides.
abstract class TimedPage implements XContext {
  int get revision;
  void setFocus(HdNode? n);
  void setValue(HdNode n, String v);

  /// The value under the timing's own.
  String under(HdNode n, String property);
  set defaultNodes(List<HdNode> v);
}

class HdTiming {
  HdTiming(HdNode timing, this.page) : clock = timing.attrs['clock'] ?? 'page' {
    for (final n in timing.all) {
      if (n.name == 'g' || n.name == 'defs') {
        final id = n.id;
        if (id != null) _groups[id] = n;
      }
    }
    _root = _Time(timing, 'par');
    for (final c in timing.children) {
      if (_read(c) case final _Time t) _root.children.add(t);
    }
  }

  final TimedPage page;
  final String clock;
  final _groups = <String, HdNode>{};
  late final _Time _root;
  double _last = -1;

  static const _kinds = {'par', 'seq', 'cue'};

  _Time? _read(HdNode n) {
    if (!_kinds.contains(n.name)) return null;
    final t = _Time(n, n.name);
    final b = n.attrs['begin'], e = n.attrs['end'], s = n.attrs['select'];
    if (b != null) {
      t.beginAt = hdTime(b);
      if (t.beginAt == null) {
        t.beginIf = XPath.parse(b);
        t.never = t.beginIf == null;
      }
    }
    if (e != null && e != 'indefinite') {
      t.endAt = hdTime(e);
      if (t.endAt == null) t.endIf = XPath.parse(e);
    }
    final d = n.attrs['dur'];
    if (d != null) t.dur = hdTime(d);
    if (s != null) {
      t.select = XPath.parse(s);
      t.never |= t.select == null;
    }
    t.hold = n.attrs['fill'] == 'hold';
    if (n.name == 'cue') {
      final use = _groups[n.attrs['use'] ?? ''];
      if (use != null) _acts(use, t.acts, 0);
      _acts(n, t.acts, 0);
    } else {
      for (final c in n.children) {
        if (_read(c) case final _Time k) t.children.add(k);
      }
    }
    return t;
  }

  void _acts(HdNode n, List<_Act> to, int deep) {
    for (final c in n.children) {
      if (c.name == 'g' && deep < 8) {
        _acts(_groups[c.attrs['use'] ?? ''] ?? c, to, deep + 1);
      } else if (c.name == 'set' || c.name == 'animate' || c.name == 'event') {
        to.add(_Act(c, {
          for (final a in c.attrs.entries)
            if (a.key.startsWith('style:') || a.key.startsWith('state:'))
              a.key: c.name == 'set' ? [a.value] : a.value.split(';').map((v) => v.trim()).where((v) => v.isNotEmpty).toList()
        }, c.attrs['additive'] == 'sum', c.attrs['calcMode'] == 'discrete'));
      }
    }
  }

  /// Start over: a new page, or the title's clock was moved.
  void restart() {
    _stop(_root);
    _last = -1;
  }

  /// Move on to [t] seconds. What happened is added to [events], what now
  /// applies to [values].
  void tick(double t, List<HdCueEvent> events, Map<HdNode, Map<String, String>> values) {
    if (clock == 'title' && _last >= 0 && (t < _last - 0.05 || t > _last + 2)) restart();
    if (!_root.active) {
      _root.active = true;
      _root.start = 0;
      _ready(_root);
    }
    if (t < _last) t = _last;
    _last = t;
    _run(_root, t, events);
    _apply(_root, t, values);
    page.defaultNodes = const [];
  }

  void _ready(_Time n) {
    n.at = 0;
    n.stopped = n.start;
    for (final c in n.children) {
      c.active = c.frozen = c.done = c.held = false;
      c.beginRev = c.endRev = -1;
    }
  }

  Object _ask(_Time c, bool begin) {
    if ((begin ? c.beginRev : c.endRev) != page.revision) {
      page.defaultNodes = c.targets;
      final v = (begin ? c.beginIf : c.endIf)!.eval(page);
      begin ? c.beginWas = v : c.endWas = v;
      begin ? c.beginRev = page.revision : c.endRev = page.revision;
    }
    return (begin ? c.beginWas : c.endWas)!;
  }

  /// Whether [c] has begun by [t], given when its turn came.
  bool _begin(_Time n, _Time c, double from, double t, List<HdCueEvent> events) {
    if (c.done || c.never) return false;
    var at = from + (c.beginAt ?? 0);
    Object? found;
    if (c.beginIf != null) {
      found = _ask(c, true);
      final yes = xBool(found);
      if (!yes || c.held) {
        c.held = yes;
        return false;
      }
      c.held = true;
      at = t;
    } else if (t < at) {
      return false;
    }
    c.targets = found is List && found.isNotEmpty ? found.whereType<HdNode>().toList() : n.targets;
    if (c.select != null) {
      page.defaultNodes = c.targets;
      final s = c.select!.eval(page);
      c.targets = s is List ? s.whereType<HdNode>().toList() : const [];
    }
    c.active = true;
    c.frozen = false;
    c.start = at;
    c.began = t;
    c.endRev = -1;
    _ready(c);
    // Long over before we came by (the title was started in the middle).
    final over = c.beginIf == null && c.dur != null && t - at - c.dur! > 0.5;
    if (!over) {
      for (final a in c.acts) {
        if (a.node.name == 'event') {
          events.add(HdCueEvent(a.node.attrs['name'] ?? '', c.targets, {
            for (final p in a.node.children)
              if (p.name == 'param') p.attrs['name'] ?? '': p.attrs['value'] ?? ''
          }));
        }
        final focus = a.props['state:focused'], value = a.props['state:value'];
        if (focus != null && focus.isNotEmpty && c.targets.isNotEmpty && (focus.last == 'true' || focus.last == '1')) {
          page.setFocus(c.targets.first);
        }
        if (value != null && value.isNotEmpty) {
          for (final e in c.targets) {
            page.setValue(e, value.last);
          }
        }
      }
    }
    return true;
  }

  bool _over(_Time n, _Time c, double t) {
    // Everything lasts until the next picture at least.
    if (c.dur != null && t - c.start >= c.dur! && (t > c.began || c.beginIf == null && t - c.start > c.dur! + 0.5)) return true;
    if (t <= c.began) return false;
    if (c.endAt != null) return t - n.start >= c.endAt!;
    if (c.endIf != null) return xBool(_ask(c, false));
    if (c.kind == 'cue' || c.dur != null || c.children.isEmpty) return false;
    // By itself once all it has to do is done, if that's certain.
    return c.kind == 'seq'
        ? c.at >= c.children.length
        : c.children.every((k) => k.beginIf == null && k.done && !k.active);
  }

  void _run(_Time n, double t, List<HdCueEvent> events) {
    if (n.kind == 'seq') {
      while (n.at < n.children.length) {
        final c = n.children[n.at];
        if (!c.active && !_begin(n, c, n.stopped, t, events)) {
          if (c.never) {
            n.at++;
            continue;
          }
          return;
        }
        _run(c, t, events);
        if (!_over(n, c, t)) return;
        n.stopped = c.dur != null ? c.start + c.dur! : t;
        _finish(c);
        n.at++;
      }
      return;
    }
    for (final c in n.children) {
      if (c.active && _over(n, c, t)) _finish(c);
      if (!c.active && !_begin(n, c, n.start, t, events)) continue;
      _run(c, t, events);
      if (_over(n, c, t)) _finish(c);
    }
  }

  void _finish(_Time c) {
    c.active = false;
    c.frozen = c.hold;
    c.done = c.beginIf == null;
    // What was asked while it ran is old.
    c.beginRev = -1;
    if (!c.hold) _stop(c);
  }

  void _stop(_Time c) {
    c.active = c.frozen = false;
    for (final k in c.children) {
      if (k.active || k.frozen) _stop(k);
    }
  }

  void _apply(_Time n, double t, Map<HdNode, Map<String, String>> values) {
    for (final c in n.children) {
      if (!c.active && !c.frozen) continue;
      if (c.kind != 'cue') {
        _apply(c, c.frozen && c.dur != null ? c.start + c.dur! : t, values);
        continue;
      }
      final d = c.dur ?? 0;
      final p = c.frozen ? 1.0 : d <= 0 ? 0.0 : ((t - c.start) / d).clamp(0.0, 1.0);
      for (final a in c.acts) {
        a.props.forEach((name, list) {
          if (list.isEmpty || name == 'state:focused' || name == 'state:value') return;
          final v = between(list, p, a.steps);
          for (final e in c.targets) {
            final m = values[e] ??= {};
            m[name] = a.sum ? addLengths(m[name] ?? page.under(e, name), v) : v;
          }
        });
      }
    }
  }
}

final _length = RegExp(r'^(-?\d*\.?\d+)\s*(px|%|em|)$');

/// '12.5px' as (12.5, 'px').
(double, String)? hdLength(String s) {
  final m = _length.firstMatch(s.trim());
  return m == null ? null : (double.parse(m[1]!), m[2]!);
}

String lengthText(double v, String unit) {
  var s = v.toStringAsFixed(3);
  if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
  return '${s == '-0' ? '0' : s}$unit';
}

String addLengths(String a, String b) {
  final x = hdLength(a), y = hdLength(b);
  if (x == null || y == null) return y == null ? a : b;
  return lengthText(x.$1 + y.$1, x.$2.isEmpty ? y.$2 : x.$2);
}

final _hex = RegExp(r'^#([0-9a-fA-F]{6})$');

/// The value a share [p] of the way along a list, spread evenly.
String between(List<String> list, double p, [bool steps = false]) {
  if (list.length == 1) return list[0];
  if (steps) return list[(p * list.length).floor().clamp(0, list.length - 1)];
  final at = p * (list.length - 1), i = at.floor().clamp(0, list.length - 2), k = at - i;
  final a = list[i], b = list[i + 1];
  if (k <= 0) return a;
  if (k >= 1) return b;
  final x = hdLength(a), y = hdLength(b);
  if (x != null && y != null) return lengthText(x.$1 + (y.$1 - x.$1) * k, y.$2.isEmpty ? x.$2 : y.$2);
  final c = _hex.firstMatch(a), d = _hex.firstMatch(b);
  if (c != null && d != null) {
    final u = int.parse(c[1]!, radix: 16), v = int.parse(d[1]!, radix: 16);
    var out = 0;
    for (final s in const [16, 8, 0]) {
      final m = u >> s & 255, n = v >> s & 255;
      out |= (m + (n - m) * k).round() << s;
    }
    return '#${out.toRadixString(16).padLeft(6, '0')}';
  }
  return a;
}
