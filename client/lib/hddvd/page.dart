/// A running page of an HD DVD's menus: what its elements look like now,
/// which is selected, and where they go on the screen.
library;

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'dom.dart';
import 'timing.dart';

/// What to draw for an element, in the page's own pixels.
class HdBox {
  HdBox(this.node, this.rect, this.opacity);
  final HdNode node;
  final Rect rect;
  final double opacity;

  /// Whether it's drawn; a hidden button can still be selected.
  bool shown = true;
  String? color;
  String? image;

  /// Fit the picture to the box, keeping its shape ("uniform") or not.
  bool fitWidth = false, fitHeight = false, uniform = true;
  double alignX = 0, alignY = 0;

  /// A hole in the menu, with the film in it.
  bool hole = false;
  String? text;
  String textColor = 'white';
  String? font;
  double fontSize = 40;
  String textAlign = 'start', displayAlign = 'before';
}

const _defaults = {
  'style:x': '0px',
  'style:y': '0px',
  'style:width': 'auto',
  'style:height': 'auto',
  'style:opacity': '1',
  'style:display': 'auto',
  'style:visibility': 'visible',
  'style:position': 'static',
  'style:anchor': 'startBefore',
  'style:backgroundFrame': '0',
  'style:color': 'white',
  'style:fontSize': '40px',
  'state:enabled': 'true',
};

/// Taken over from what an element is in.
const _inherited = {
  'style:color', 'style:font', 'style:fontSize', 'style:fontStyle', 'style:lineHeight', 'style:textAlign', 'style:visibility', //
};

const _selectable = {'button', 'input', 'area', 'object'};

class _Move {
  _Move(this.node, this.name, this.values, this.start, this.seconds);
  final HdNode node;
  final String name;
  final List<String> values;
  final double start, seconds;
}

class HdPage implements TimedPage {
  HdPage(this.root, {this.size = const Size(1920, 1080), Map<String, Object>? variables}) : variables = variables ?? {} {
    changed();
    for (final n in root.all) {
      if (n.name == 'timing') _timings.add(HdTiming(n, this));
      if (n.attrs['state:value'] case final String v) values[n] = v;
    }
    focused = root.all.where((n) => n.attrs['state:focused'] == 'true' && _selectable.contains(n.name)).firstOrNull;
  }

  @override
  final HdNode root;
  final Size size;
  final Map<String, Object> variables;
  final Map<HdNode, String> values = {};
  final _timings = <HdTiming>[];
  final _moves = <_Move>[];
  Map<String, HdNode> _ids = {};
  Map<String, List<HdNode>> _classes = {};

  @override
  int revision = 0;
  HdNode? focused, actioned, pointed;
  List<HdNode> _defaultNodes = const [];

  @override
  set defaultNodes(List<HdNode> v) => _defaultNodes = v;
  @override
  List<HdNode> get defaults => _defaultNodes;

  /// Elements came, went or got another name.
  void changed() {
    _ids = {};
    _classes = {};
    for (final n in root.all) {
      final id = n.id;
      if (id != null) _ids.putIfAbsent(id, () => n);
      for (final c in n.attrs['class']?.split(RegExp(r'\s+')) ?? const <String>[]) {
        if (c.isNotEmpty) (_classes[c] ??= []).add(n);
      }
    }
    if (focused != null && !focused!.within(root)) focused = null;
    revision++;
  }

  @override
  HdNode? byId(String id) => _ids[id];
  @override
  List<HdNode> byClass(String name) => _classes[name] ?? const [];
  @override
  Object variable(String name) => variables[name] ?? '';

  void setVariable(String name, Object v) {
    if (variables[name] == v) return;
    variables[name] = v;
    revision++;
  }

  // ---- values ----------------------------------------------------------------

  String? _styled(HdNode n, String name, [int deep = 0]) {
    final v = n.attrs[name];
    if (v != null || deep > 6) return v;
    final s = n.attrs['style'];
    if (s == null) return null;
    String? found;
    for (final id in s.split(RegExp(r'\s+'))) {
      final e = _ids[id];
      if (e != null && e.name == 'style') found = _styled(e, name, deep + 1) ?? found;
    }
    return found;
  }

  /// As it's written, by whoever has the last word.
  String? raw(HdNode n, String name) => n.moving[name] ?? n.script[name] ?? n.timed[name] ?? _styled(n, name);

  String _settle(HdNode n, String name, String? v) {
    HdNode? at = n;
    while (v == 'inherit' || v == null && _inherited.contains(name)) {
      at = at!.parent;
      if (at == null) break;
      v = raw(at, name);
    }
    return v == null || v == 'inherit' ? _defaults[name] ?? '' : v;
  }

  String value(HdNode n, String name) => _settle(n, name, raw(n, name));

  @override
  String under(HdNode n, String property) => _settle(n, property, _styled(n, property));

  @override
  String property(HdNode n, String name) => switch (name) {
        'state:focused' => identical(n, focused) ? 'true' : 'false',
        'state:actioned' => identical(n, actioned) ? 'true' : 'false',
        'state:pointer' => identical(n, pointed) ? 'true' : 'false',
        'state:foreground' => 'true',
        'state:value' => values[n] ?? '',
        _ => value(n, name),
      };

  @override
  void setValue(HdNode n, String v) {
    if (values[n] == v) return;
    values[n] = v;
    revision++;
  }

  void setScript(HdNode n, String name, String v) {
    if (name == 'state:focused') {
      if (v == 'true' || v == '1') setFocus(n);
      return;
    }
    if (name == 'state:value') return setValue(n, v);
    if (name == 'state:actioned' || name == 'state:pointer') return; // the user's alone
    _moves.removeWhere((m) => identical(m.node, n) && m.name == name);
    n.moving.remove(name);
    if (n.script[name] == v) return;
    n.script[name] = v;
    revision++;
  }

  void unset(HdNode n, String name) {
    _moves.removeWhere((m) => identical(m.node, n) && m.name == name);
    final a = n.moving.remove(name), b = n.script.remove(name);
    if (a != null || b != null) revision++;
  }

  /// The script moves a property through [list] in [seconds]; it stays at
  /// the last one until the script unsets it.
  void animate(HdNode n, String name, String list, double seconds, double now) {
    final v = list.split(';').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (v.isEmpty) return;
    setScript(n, name, seconds > 0 ? v.first : v.last);
    if (seconds > 0 && v.length > 1) _moves.add(_Move(n, name, v, now, seconds));
  }

  // ---- time ------------------------------------------------------------------

  /// Move on. [page] and [app] are how long each has run, [title] is where the
  /// title is.
  List<HdCueEvent> tick({required double page, required double app, required double title}) {
    for (final m in [..._moves]) {
      final p = ((app - m.start) / m.seconds).clamp(0.0, 1.0);
      final v = between(m.values, p);
      if (p >= 1) {
        _moves.remove(m);
        m.node.moving.remove(m.name);
        m.node.script[m.name] = v;
        revision++;
      } else if (m.node.moving[m.name] != v) {
        m.node.moving[m.name] = v;
        revision++;
      }
    }
    final events = <HdCueEvent>[];
    final now = <HdNode, Map<String, String>>{};
    for (final t in _timings) {
      t.tick(switch (t.clock) { 'title' => title, 'application' => app, _ => page }, events, now);
    }
    var different = now.length != _timed.length;
    if (!different) {
      for (final e in now.entries) {
        final was = _timed[e.key];
        if (was == null || was.length != e.value.length || e.value.entries.any((v) => was[v.key] != v.value)) {
          different = true;
          break;
        }
      }
    }
    if (different) {
      for (final n in _timed.keys) {
        n.timed = const {};
      }
      now.forEach((n, v) => n.timed = v);
      _timed = now;
      revision++;
    }
    return events;
  }

  Map<HdNode, Map<String, String>> _timed = {};

  // ---- selecting -------------------------------------------------------------

  bool canSelect(HdNode n) {
    if (!_selectable.contains(n.name) || value(n, 'state:enabled') == 'false' || !n.within(root)) return false;
    for (HdNode? p = n; p != null; p = p.parent) {
      if (value(p, 'style:display') == 'none') return false;
    }
    return true;
  }

  @override
  void setFocus(HdNode? n) {
    if (identical(n, focused) || n != null && (!_selectable.contains(n.name) || !n.within(root))) return;
    focused = n;
    revision++;
  }

  void setActioned(HdNode? n) {
    if (identical(n, actioned)) return;
    actioned = n;
    revision++;
  }

  void setPointed(HdNode? n) {
    if (identical(n, pointed)) return;
    pointed = n;
    revision++;
  }

  /// Move the selection: 'Up', 'Down', 'Left', 'Right', 'LeftUp'... To the
  /// element the disc names, or else the nearest that way.
  bool navigate(String way) {
    final from = focused;
    final all = boxes((_) => null).where((b) => canSelect(b.node)).toList();
    if (from == null || !canSelect(from)) {
      int order(HdNode n) => int.tryParse(value(n, 'style:navIndex')) ?? 1 << 20;
      final first = all.where((b) => b.shown && !b.rect.isEmpty).toList();
      if (first.isEmpty) return false;
      setFocus(first.reduce((a, b) => order(b.node) < order(a.node) ? b : a).node);
      return true;
    }
    final to = raw(from, 'style:nav$way');
    if (to != null && to != 'auto') {
      final n = byId(to.trim());
      if (to == 'none' || n == null || !canSelect(n)) return false;
      setFocus(n);
      return true;
    }
    final here = all.where((b) => identical(b.node, from)).firstOrNull?.rect.center;
    if (here == null) return false;
    HdNode? best;
    var least = double.infinity;
    for (final b in all) {
      if (identical(b.node, from) || !b.shown || b.rect.isEmpty) continue;
      final d = b.rect.center - here;
      final (along, off) = switch (way) {
        'Up' => (-d.dy, d.dx.abs()),
        'Down' => (d.dy, d.dx.abs()),
        'Left' => (-d.dx, d.dy.abs()),
        'Right' => (d.dx, d.dy.abs()),
        _ => (0.0, 0.0),
      };
      if (along <= 1) continue;
      final cost = along + off * 2;
      if (cost < least) {
        least = cost;
        best = b.node;
      }
    }
    if (best == null) return false;
    setFocus(best);
    return true;
  }

  /// Whether [n] is a button too small to see: some discs keep theirs as dots
  /// in a corner and show the choices as pictures of their own.
  bool isDot(HdNode n) {
    double? of(String name) => _px(value(n, name), size.width);
    return images(n).isEmpty && (of('style:width') ?? 99) <= 16 && (of('style:height') ?? 99) <= 16;
  }

  /// [from] and every button its arrows lead to.
  List<HdNode> around(HdNode from) {
    final all = [from];
    for (var i = 0; i < all.length && all.length < 24; i++) {
      for (final way in const ['Up', 'Down', 'Left', 'Right']) {
        final n = byId(raw(all[i], 'style:nav$way')?.trim() ?? '');
        if (n != null && !all.contains(n) && canSelect(n)) all.add(n);
      }
    }
    return all;
  }

  /// The pictures on the page that can look different (lit up, pressed).
  List<HdBox> pictures(Size? Function(String url) natural) =>
      boxes(natural).where((b) => b.shown && b.opacity > 0.05 && images(b.node).length > 1).toList();

  /// The button at a place on the page.
  HdNode? at(Offset p, Size? Function(String url) natural) {
    for (final b in boxes(natural).reversed) {
      if (b.rect.contains(p) && b.node.name != 'object' && canSelect(b.node)) return b.node;
    }
    return null;
  }

  // ---- layout ----------------------------------------------------------------

  /// Everything there is on the page, back to front. [natural] gives a
  /// picture's own size, or null while it isn't known.
  List<HdBox> boxes(Size? Function(String url) natural) {
    final out = <HdBox>[];
    final body = root.all.where((n) => n.name == 'body').firstOrNull;
    if (body != null) _place(body, Offset.zero & size, 0, 1, true, out, natural);
    return out;
  }

  static double? _px(String v, double of) {
    final l = hdLength(v);
    return l == null ? null : l.$2 == '%' ? l.$1 / 100 * of : l.$2 == 'em' ? l.$1 * 40 : l.$1;
  }

  static final _url = RegExp(r'''url\(\s*['"]?([^'")]+)['"]?\s*\)''');

  /// The pictures an element can have behind it.
  List<String> images(HdNode n) => [
        for (final m in _url.allMatches(value(n, 'style:backgroundImage'))) resolve(n, m[1]!),
      ];

  /// A file's full address, from what the page calls it.
  static String resolve(HdNode n, String name) {
    name = name.trim();
    if (name.contains('://')) return name;
    final b = n.base ?? '';
    return '${b.endsWith('/') ? b : b.substring(0, b.lastIndexOf('/') + 1)}$name';
  }

  double _place(HdNode n, Rect parent, double flow, double opacity, bool under, List<HdBox> out,
      Size? Function(String url) natural) {
    if (value(n, 'style:display') == 'none') return 0;
    // An element's transparency covers what's in it, so one that says it
    // takes over its parent's has that already.
    final own = raw(n, 'style:opacity');
    if (own != null && own != 'inherit') opacity *= (double.tryParse(own) ?? 1).clamp(0.0, 1.0);

    final list = images(n);
    String? image;
    if (list.isNotEmpty) {
      image = list[(int.tryParse(value(n, 'style:backgroundFrame')) ?? 0).clamp(0, list.length - 1)];
    }
    final src = n.attrs['src'], type = n.attrs['type'] ?? '';
    final hole = n.name == 'object' && type == 'application/x-clearrect';
    if (n.name == 'object' && src != null && type.startsWith('image/')) image = resolve(n, src);
    final own_ = image == null ? null : natural(image);

    final absolute = value(n, 'style:position') == 'absolute';
    var w = _px(value(n, 'style:width'), parent.width);
    var h = _px(value(n, 'style:height'), parent.height);
    w ??= n.name == 'body' ? parent.width : absolute || n.name != 'div' && n.name != 'p' ? own_?.width ?? parent.width : parent.width;
    final auto = h == null;
    h ??= n.name == 'body' ? parent.height : own_?.height ?? 0;
    w = math.max(0, w);
    h = math.max(0, h);
    var x = parent.left, y = parent.top;
    if (absolute || value(n, 'style:position') == 'relative') {
      x += _px(value(n, 'style:x'), parent.width) ?? 0;
      y += _px(value(n, 'style:y'), parent.height) ?? 0;
      final a = value(n, 'style:anchor');
      if (a == 'center' || a.startsWith('center')) x -= w / 2;
      if (a.startsWith('end')) x -= w;
      if (a == 'center' || a.endsWith('Center')) y -= h / 2;
      if (a.endsWith('After')) y -= h;
    }
    if (!absolute) y += flow;

    final text = n.name == 'input' ? values[n] ?? '' : _text(n);
    final size = _px(value(n, 'style:fontSize'), 40) ?? 40;
    if (auto && h == 0 && text.isNotEmpty) h = size * 1.25 * '\n'.allMatches('$text\n').length;

    final shown = under && value(n, 'style:visibility') != 'hidden';
    final b = HdBox(n, Rect.fromLTWH(x, y, w, h), opacity)
      ..shown = shown && opacity > 0
      ..image = image
      ..hole = hole
      ..fitWidth = value(n, 'style:contentWidth') == 'scale-to-fit'
      ..fitHeight = value(n, 'style:contentHeight') == 'scale-to-fit'
      ..uniform = value(n, 'style:scaling') != 'non-uniform'
      ..alignX = _align(value(n, 'style:backgroundPositionHorizontal'))
      ..alignY = _align(value(n, 'style:backgroundPositionVertical'));
    final c = value(n, 'style:backgroundColor');
    if (c.isNotEmpty && c != 'transparent') b.color = c;
    if (text.isNotEmpty) {
      b
        ..text = text
        ..textColor = value(n, 'style:color')
        ..font = value(n, 'style:font')
        ..fontSize = size
        ..textAlign = value(n, 'style:textAlign')
        ..displayAlign = value(n, 'style:displayAlign');
    }
    if (n.name == 'object' && src != null && image != null && raw(n, 'style:width') != null) b.fitWidth = b.fitHeight = true;
    out.add(b);
    var inside = 0.0;
    for (final c in n.children) {
      if (c.isText || c.name == 'span' || c.name == 'br') continue;
      final used = _place(c, b.rect, inside, opacity, under, out, natural);
      inside += used;
    }
    return absolute ? 0 : math.max(h, auto ? inside : 0);
  }

  static double _align(String v) => switch (v) {
        'center' => 0.5,
        'right' || 'bottom' || 'end' || 'after' => 1,
        _ => (hdLength(v)?.$2 == '%') ? hdLength(v)!.$1 / 100 : 0,
      };

  static String _text(HdNode n) {
    final s = StringBuffer();
    void add(HdNode n) {
      for (final c in n.children) {
        if (c.isText) {
          s.write(c.text!.replaceAll(RegExp(r'\s+'), ' '));
        } else if (c.name == 'br') {
          s.write('\n');
        } else if (c.name == 'span') {
          add(c);
        }
      }
    }

    add(n);
    return s.toString().split('\n').map((l) => l.trim()).join('\n').trim();
  }
}
