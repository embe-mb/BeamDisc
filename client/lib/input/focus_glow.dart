import 'dart:math';
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../settings.dart';
import '../ui_scale.dart';
import 'gamepad.dart';

/// Shows what a remote, a gamepad or a keyboard is on: a bright frame around
/// it, which glides over to the next one. Over the whole app, so that it's the
/// same everywhere. It goes when the mouse or a finger takes over.
class FocusGlow extends StatefulWidget {
  const FocusGlow({super.key, required this.child});
  final Widget child;

  /// A keyboard or a remote is moving through the controls.
  static final keys = ValueNotifier<bool>(false);

  @override
  State<FocusGlow> createState() => _FocusGlowState();
}

/// What the frame goes around in a control that isn't all of it: the poster
/// without its title, say.
class GlowHere extends StatelessWidget {
  const GlowHere({super.key, this.radius = double.infinity, required this.child});

  /// Of its corners; round if larger than it can be.
  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// Where the frame is.
@immutable
class _Frame {
  const _Frame(this.rect, this.radius, this.clip, this.opacity);

  /// Of the frame itself: around the control, or just inside a row, which has
  /// others right above and below it.
  final Rect rect, clip;
  final double radius, opacity;
}

class _FocusGlowState extends State<FocusGlow> with SingleTickerProviderStateMixin {
  late final _glide = AnimationController(vsync: this, duration: const Duration(milliseconds: 170), value: 1)..addListener(_draw);
  final _shown = ValueNotifier<_Frame?>(null);
  final _canvas = GlobalKey();
  FocusNode? _node;
  _Frame? _from;
  bool _waiting = false;

  /// The [GlowHere] in [_node], if it has one.
  Element? _here;

  static final _moves = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.tab,
  };

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    FocusManager.instance.addListener(_look);
    FocusGlow.keys.addListener(_look);
    Gamepad.inUse.addListener(_look);
    UiScale.mode.addListener(_modeChanged);
    _modeChanged();
  }

  /// Made for a remote, the TV layout shows it from the start.
  void _modeChanged() {
    if (UiScale.mode.value == UiMode.tv) FocusGlow.keys.value = true;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    FocusManager.instance.removeListener(_look);
    FocusGlow.keys.removeListener(_look);
    Gamepad.inUse.removeListener(_look);
    UiScale.mode.removeListener(_modeChanged);
    _glide.dispose();
    _shown.dispose();
    super.dispose();
  }

  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent) return false;
    final enter = e.logicalKey == LogicalKeyboardKey.enter &&
        FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() == null;
    if (enter || _moves.contains(e.logicalKey)) FocusGlow.keys.value = true;
    return false;
  }

  bool get _on => FocusGlow.keys.value || Gamepad.inUse.value;

  /// The focus moved, or how it's moved changed.
  void _look() {
    final n = FocusManager.instance.primaryFocus;
    if (n != _node) {
      final before = _node;
      _node = n;
      _here = null;
      n?.context?.visitChildElements(_search);
      _from = _shown.value;
      // On another page or window it starts anew instead of flying across.
      final same = before?.enclosingScope == n?.enclosingScope && before?.context != null;
      if (_from != null && same) {
        _glide.forward(from: 0);
      } else {
        _from = null;
        _glide.value = 1;
      }
    }
    _after();
    if (_on || _shown.value != null) WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _search(Element e) {
    if (_here != null || e.widget is Focus) return;
    if (e.widget is GlowHere) {
      _here = e;
    } else {
      e.visitChildElements(_search);
    }
  }

  /// Follows the control as the page moves: after each frame there is, without
  /// asking for any itself.
  void _after() {
    if (_waiting) return;
    _waiting = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _waiting = false;
      if (!mounted) return;
      _draw();
      if (_on) _after();
    });
  }

  void _draw() {
    final to = _on ? _target() : null;
    final from = _from, t = Curves.easeOutCubic.transform(_glide.value);
    final next = to == null || from == null || _glide.value == 1
        ? to
        : _Frame(Rect.lerp(from.rect, to.rect, t)!, lerpDouble(from.radius, to.radius, t)!, to.clip.expandToInclude(from.clip), to.opacity);
    final was = _shown.value;
    if (was?.rect != next?.rect || was?.radius != next?.radius || was?.clip != next?.clip || was?.opacity != next?.opacity) {
      _shown.value = next;
    }
  }

  _Frame? _target() {
    final node = _node, at = node?.context;
    final canvas = _canvas.currentContext?.findRenderObject();
    if (node == null || node is FocusScopeNode || at == null || !at.mounted || canvas is! RenderBox || !canvas.hasSize) return null;
    var box = at.findRenderObject();
    var radius = 10.0, boxed = false, row = false, label = 0.0;
    // Around a whole text or drop-down box, not only what's in it, but not
    // the small print under it either.
    final field = _fieldOf(at as Element);
    if (field != null) {
      box = (_outline(field) ?? field).renderObject;
      radius = 4;
      boxed = true;
      // Its name sits on the box's top edge, and isn't to be cut through.
      final w = field.widget as InputDecorator, d = w.decoration;
      if ((d.labelText != null || d.label != null) && (w.isFocused || !w.isEmpty)) label = 8;
    }
    final here = _here?.mounted == true ? _here : null;
    final b = here?.renderObject ?? box;
    if (b is! RenderBox || !b.attached || !b.hasSize || b.size.isEmpty) return null;
    Rect local(RenderBox r) => MatrixUtils.transformRect(r.getTransformTo(canvas), Offset.zero & r.size);
    var rect = local(b);
    final all = Offset.zero & canvas.size;
    // What fills the window, as a film does, is not one of several controls.
    if (rect.width > all.width * 0.8 && rect.height > all.height * 0.6) return null;
    if (here == null && label > 0) rect = Rect.fromLTRB(rect.left, rect.top - label, rect.right, rect.bottom);
    if (here != null) {
      radius = min((here.widget as GlowHere).radius, rect.shortestSide / 2);
    } else if (!boxed) {
      final ink = at.findAncestorWidgetOfExactType<InkWell>();
      final r = ink == null ? null : _radiusOf(ink, rect);
      if (r != null) radius = r;
      row = r == null && rect.width > rect.height * 3;
    }

    // As faded as what it's around.
    var opacity = 1.0;
    for (RenderObject? r = b; r != null && r != canvas; r = r.parent) {
      if (r is RenderOpacity) opacity *= r.opacity;
      if (r is RenderAnimatedOpacity) opacity *= r.opacity.value;
      if (r is RenderOffstage && r.offstage) opacity = 0;
    }
    if (opacity < 0.05) return null;

    // Not over what the page scrolls under.
    var clip = all;
    for (var s = Scrollable.maybeOf(at); s != null; s = Scrollable.maybeOf(s.context)) {
      final v = s.context.findRenderObject();
      if (v is RenderBox && v.hasSize) clip = clip.intersect(local(v).inflate(10));
    }
    return clip.isEmpty || !clip.overlaps(rect) ? null : _Frame(rect.inflate(row ? -1 : 3), radius + (row ? -1 : 3), clip, opacity);
  }

  /// The text box [at] is in, or the drop-down box it's around.
  static Element? _fieldOf(Element at) {
    Element? found;
    var steps = 0;
    at.visitAncestorElements((e) {
      if (e.widget is InputDecorator) {
        found = e;
        return false;
      }
      // (A button in a text box is its own control.)
      return ++steps < 40 && e.widget is! Scrollable && e.widget is! ButtonStyleButton;
    });
    for (Element? e = at; found == null && e != null && steps < 90; steps++) {
      if (e.widget is InputDecorator) {
        found = e;
        break;
      }
      // Only down a single line: a page isn't a box for having one on it.
      Element? only;
      var n = 0;
      e.visitChildElements((c) {
        only = c;
        n++;
      });
      e = n == 1 ? only : null;
    }
    return found;
  }

  /// The box itself in an [InputDecorator]: what its border is drawn on.
  static Element? _outline(Element field) {
    Element? found;
    void look(Element e) {
      if (found != null || e.widget is EditableText) return;
      final w = e.widget;
      if (w is CustomPaint && w.foregroundPainter != null && w.child == null) {
        found = e;
      } else {
        e.visitChildElements(look);
      }
    }

    field.visitChildElements(look);
    return found;
  }

  double? _radiusOf(InkWell w, Rect r) => switch (w.customBorder) {
        StadiumBorder() || CircleBorder() => r.shortestSide / 2,
        RoundedRectangleBorder(:final borderRadius) => borderRadius.resolve(TextDirection.ltr).topLeft.x,
        _ => w.borderRadius?.topLeft.x,
      };

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => FocusGlow.keys.value = false,
        onPointerHover: (e) {
          if (e.delta.distance > 2) FocusGlow.keys.value = false;
        },
        child: Stack(fit: StackFit.passthrough, children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(key: _canvas, painter: _GlowPainter(_shown, Theme.of(context).colorScheme.primary)),
              ),
            ),
          ),
        ]),
      );
}

class _GlowPainter extends CustomPainter {
  _GlowPainter(this.frame, this.color) : super(repaint: frame);
  final ValueListenable<_Frame?> frame;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final f = frame.value;
    if (f == null) return;
    canvas.clipRect(f.clip);
    final around = RRect.fromRectAndRadius(f.rect, Radius.circular(f.radius));
    Paint line(Color c, double width) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = c.withValues(alpha: c.a * f.opacity);
    canvas.drawRRect(around, line(color.withValues(alpha: 0.5), 7)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7));
    // Dark outside it, so that it shows on a bright picture too.
    canvas.drawRRect(around, line(const Color(0xB0000000), 4));
    canvas.drawRRect(around, line(Colors.white, 2));
  }

  @override
  bool shouldRepaint(_GlowPainter old) => old.frame != frame || old.color != color;
}
