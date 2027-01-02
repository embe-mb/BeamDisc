import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'gamepad.dart';

/// Moves the focus as usual, bringing what it lands on to the middle of a list
/// rather than just inside its edge. Up and Down also scroll through what
/// can't be chosen, long text say, before going on to the next control or past
/// the end: a remote or a gamepad has no other way to see it.
class CenteredFocus extends StatelessWidget {
  const CenteredFocus({super.key, required this.child});
  final Widget child;

  static void _focus(FocusNode node,
      {ScrollPositionAlignmentPolicy? alignmentPolicy, double? alignment, Duration? duration, Curve? curve}) {
    node.requestFocus();
    final at = node.context;
    if (at == null) return;
    Scrollable.ensureVisible(at, alignment: 0.5, duration: const Duration(milliseconds: 120), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) =>
      FocusTraversalGroup(policy: _ReadingPolicy(requestFocusCallback: _focus), child: child);
}

/// Moves as Flutter does, without going past what's off to the side.
///
/// Up and Down look straight above or below first, and so skip what is between
/// there but not in line: a picture at the right of a page, or the tabs under
/// a button. The nearest of those is next instead. Not within a column: what's
/// beside that is reached with Left and Right.
class NoSkipPolicy extends ReadingOrderTraversalPolicy {
  NoSkipPolicy({required TraversalRequestFocusCallback requestFocusCallback})
      : super(requestFocusCallback: (node, {alignmentPolicy, alignment, duration, curve}) => requestFocusCallback(_passed(node) ?? node,
            alignmentPolicy: alignmentPolicy, alignment: alignment, duration: duration, curve: curve));

  /// Where an arrow key is moving on from, while it does.
  static (FocusNode, bool down)? _moving;

  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    final down = direction == TraversalDirection.down;
    _moving = down || direction == TraversalDirection.up ? (currentNode, down) : null;
    try {
      return super.inDirection(currentNode, direction);
    } finally {
      _moving = null;
    }
  }

  static FocusNode? _passed(FocusNode to) {
    final (from, down) = _moving ?? (to, true);
    if (from == to || from.context == null || to.context == null) return null;
    final a = from.rect, b = to.rect;
    if ((a.left - b.left).abs() < 8 && (a.right - b.right).abs() < 8) return null;
    ScrollableState? listOf(FocusNode n) => Scrollable.maybeOf(n.context!, axis: Axis.vertical);
    final fromList = listOf(from), toList = listOf(to);
    FocusNode? best;
    var near = double.infinity, side = double.infinity;
    for (final n in from.nearestScope?.traversalDescendants ?? const <FocusNode>[]) {
      if (n == from || n == to || n.context == null) continue;
      final r = n.rect;
      if (down ? r.top < a.bottom - 1 || r.bottom > b.top + 1 : r.bottom > a.top + 1 || r.top < b.bottom - 1) continue;
      final list = listOf(n);
      if (list != fromList && list != toList && list != null) continue;
      // On the way out of a list, or into one, what's scrolled away in it
      // isn't in between.
      if (fromList != toList && list != null) {
        final v = list.context.findRenderObject();
        if (v is! RenderBox || !v.hasSize || !(v.localToGlobal(Offset.zero) & v.size).contains(r.center)) continue;
      }
      final d = down ? r.top - a.bottom : a.top - r.bottom, x = (r.center.dx - a.center.dx).abs();
      if (d < near - 4 || (d < near + 4 && x < side)) (best, near, side) = (n, d, x);
    }
    return best;
  }
}

class _ReadingPolicy extends NoSkipPolicy {
  _ReadingPolicy({required super.requestFocusCallback});

  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) =>
      _read(currentNode, direction) || super.inDirection(currentNode, direction);

  /// Scrolls instead of moving on, if there is something to see first.
  static bool _read(FocusNode node, TraversalDirection direction) {
    if (direction != TraversalDirection.up && direction != TraversalDirection.down) return false;
    final at = node.context;
    final list = at == null ? null : Scrollable.maybeOf(at, axis: Axis.vertical);
    final box = list?.context.findRenderObject();
    if (list == null || box is! RenderBox || !box.hasSize || !list.position.hasContentDimensions) return false;
    final pos = list.position;
    final view = box.localToGlobal(Offset.zero) & box.size;
    // Measured the way it goes: how far something is past the view's far edge.
    final down = direction == TraversalDirection.down;
    double past(double y) => down ? y - view.bottom : view.top - y;
    final left = down ? pos.maxScrollExtent - pos.pixels : pos.pixels - pos.minScrollExtent;
    if (left < 1) return false;

    // The control itself, if it was left behind out of view, or else the next.
    final from = node.rect;
    double? next;
    if (past(from.center.dy) > 0) {
      next = past(from.center.dy);
    } else {
      for (final n in node.nearestScope?.traversalDescendants ?? const <FocusNode>[]) {
        if (n == node || n.context == null || Scrollable.maybeOf(n.context!, axis: Axis.vertical) != list) continue;
        final r = n.rect;
        if (down ? r.center.dy <= from.bottom : r.center.dy >= from.top) continue;
        final p = past(r.center.dy);
        if (next == null || p < next) next = p;
      }
      // Near enough that bringing it to the middle passes nothing unseen.
      if (next != null && next <= view.height * 0.45) return false;
    }
    final step = [left, view.height * 0.6, if (next != null) next + view.height * 0.25].reduce((a, b) => a < b ? a : b);
    pos.animateTo(pos.pixels + (down ? step : -step), duration: const Duration(milliseconds: 160), curve: Curves.easeOut);
    return true;
  }
}

/// Something to read, not to press, that a remote or a gamepad can stop at: a
/// page with nothing to press can't be gone through otherwise.
class ReadStop extends StatefulWidget {
  const ReadStop({super.key, required this.child});
  final Widget child;

  @override
  State<ReadStop> createState() => _ReadStopState();
}

class _ReadStopState extends State<ReadStop> {
  bool _lit = false;

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
        onShowFocusHighlight: (v) => setState(() => _lit = v),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(width: 2, color: _lit ? Theme.of(context).colorScheme.primary : Colors.transparent),
          ),
          child: widget.child,
        ),
      );
}

/// A part that opens and closes. Opening it scrolls to what it holds: as much
/// as fits, from its heading on.
class OpeningTile extends StatelessWidget {
  const OpeningTile({super.key, required this.builder});

  /// Builds the tile, with what it calls when it opens or closes.
  final Widget Function(ValueChanged<bool> onExpansionChanged) builder;

  @override
  Widget build(BuildContext context) => builder((open) async {
        if (!open) return;
        // Once it has finished growing.
        await Future<void>.delayed(const Duration(milliseconds: 250));
        for (final edge in const [
          ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ]) {
          if (!context.mounted) return;
          await Scrollable.ensureVisible(context,
              alignmentPolicy: edge, duration: const Duration(milliseconds: 160), curve: Curves.easeOut);
        }
      });
}

/// Around the whole app: the arrows leave a text box (they are all one line).
/// A gamepad or a TV remote has no Tab key, so a control that keeps the arrows
/// to itself is a trap. With a keyboard, Left and Right first go through the
/// text.
///
/// On Android this also brings up the on-screen keyboard where the system
/// wouldn't: a remote's OK on a text box, and a box that is chosen already as
/// the app starts, before Android lets it ask for one.
///
/// It is also where Esc goes back a page.
class ArrowsLeaveText extends StatefulWidget {
  const ArrowsLeaveText({super.key, required this.child});
  final Widget child;

  @override
  State<ArrowsLeaveText> createState() => _ArrowsLeaveTextState();
}

class _ArrowsLeaveTextState extends State<ArrowsLeaveText> {
  Timer? _ask;
  FocusNode? _asked;
  bool _first = true;

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform == TargetPlatform.android) FocusManager.instance.addListener(_chosen);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_chosen);
    _ask?.cancel();
    super.dispose();
  }

  static EditableTextState? _box() => FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>();

  void _chosen() {
    final n = FocusManager.instance.primaryFocus;
    if (n == _asked) return;
    _asked = n;
    _ask?.cancel();
    if (_box() == null) return;
    // A TV can take a while to hand a starting app the screen.
    final waits = [500, if (_first) 1500];
    _first = false;
    void next() {
      if (waits.isEmpty) return;
      _ask = Timer(Duration(milliseconds: waits.removeAt(0)), () {
        final box = _box();
        if (!mounted || box == null || FocusManager.instance.primaryFocus != n) return;
        // (Up already: it takes its place at the bottom.)
        if (View.of(context).viewInsets.bottom > 0) return;
        box.requestKeyboard();
        next();
      });
    }

    next();
  }

  /// Esc leaves a page, as Back does on a remote; what opens over one closes
  /// by itself.
  static KeyEventResult _back() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    final route = ctx == null ? null : ModalRoute.of(ctx);
    if (route is! PageRoute || route.isFirst) return KeyEventResult.ignored;
    route.navigator?.maybePop();
    return KeyEventResult.handled;
  }

  static KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) return _back();
    if (defaultTargetPlatform == TargetPlatform.android &&
        (e.logicalKey == LogicalKeyboardKey.select || e.logicalKey == LogicalKeyboardKey.gameButtonA)) {
      final box = _box();
      if (box == null) return KeyEventResult.ignored;
      if (e is KeyDownEvent) box.requestKeyboard();
      return KeyEventResult.handled;
    }
    final dir = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
      LogicalKeyboardKey.arrowRight => TraversalDirection.right,
      _ => null,
    };
    final keys = HardwareKeyboard.instance;
    if (dir == null || keys.isShiftPressed || keys.isControlPressed || keys.isAltPressed) return KeyEventResult.ignored;
    final focus = FocusManager.instance.primaryFocus;
    final box = focus?.context?.findAncestorStateOfType<EditableTextState>();
    if (box == null) return KeyEventResult.ignored;
    final v = box.textEditingValue, at = v.selection;
    final leaves = Gamepad.inUse.value ||
        switch (dir) {
          TraversalDirection.left => at.isCollapsed && at.baseOffset <= 0,
          TraversalDirection.right => at.isCollapsed && at.baseOffset >= v.text.length,
          _ => true,
        };
    if (!leaves) return KeyEventResult.ignored;
    focus!.focusInDirection(dir);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) =>
      Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _onKey, child: widget.child);
}

const _arrows = {
  SingleActivator(LogicalKeyboardKey.arrowUp): DirectionalFocusIntent(TraversalDirection.up),
  SingleActivator(LogicalKeyboardKey.arrowDown): DirectionalFocusIntent(TraversalDirection.down),
  SingleActivator(LogicalKeyboardKey.arrowLeft): DirectionalFocusIntent(TraversalDirection.left),
  SingleActivator(LogicalKeyboardKey.arrowRight): DirectionalFocusIntent(TraversalDirection.right),
};

/// Choices of which one is picked. Flutter's own [RadioGroup] picks the next
/// choice with every arrow, round and round; here the arrows move through the
/// choices and on past them, and A, OK, Enter or Space picks.
class Choices<T> extends StatelessWidget {
  const Choices({super.key, required this.value, required this.onChanged, required this.child});
  final T value;
  final ValueChanged<T?> onChanged;
  final Widget child;

  @override
  Widget build(BuildContext context) => RadioGroup<T>(
        groupValue: value,
        onChanged: onChanged,
        child: Shortcuts(shortcuts: _arrows, child: CenteredFocus(child: child)),
      );
}

/// A row to select with [buttons] of its own at the end. They are beside it and
/// not in it, as a [ListTile.trailing] is: the arrows only look past a row's
/// edge, and would never find them there.
class RowWithButtons extends StatelessWidget {
  const RowWithButtons({super.key, required this.row, required this.buttons});
  final Widget row;
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(child: row),
        if (buttons.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 8, right: 12),
            child: Row(mainAxisSize: MainAxisSize.min, children: buttons),
          ),
      ]);
}

/// Hides the mouse pointer while a gamepad is in use, until the mouse moves or
/// the screen is touched.
class PointerHider extends StatefulWidget {
  const PointerHider({super.key, required this.child});
  final Widget child;

  @override
  State<PointerHider> createState() => _PointerHiderState();
}

class _PointerHiderState extends State<PointerHider> {
  /// Where the mouse is, and where it was when the pad took over.
  Offset? _at, _from;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  static final _remote = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.select,
  };

  /// Shows which control is chosen once a remote moves through them. Flutter
  /// does so by itself only for keys of a device of their own: those that a
  /// TV passes on over HDMI, or a remote on a phone, look to it like an
  /// on-screen keyboard's.
  bool _onKey(KeyEvent e) {
    if (defaultTargetPlatform == TargetPlatform.android && e is KeyDownEvent && _remote.contains(e.logicalKey)) {
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    }
    return false;
  }

  void _touched() {
    Gamepad.inUse.value = false;
    if (defaultTargetPlatform == TargetPlatform.android) {
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _touched(),
        onPointerHover: (e) {
          _at = e.localPosition;
          if (!Gamepad.inUse.value) return;
          // Some systems report a mouse that hasn't moved.
          final from = _from ??= e.position;
          if ((e.position - from).distance > 4) Gamepad.inUse.value = false;
        },
        child: ValueListenableBuilder(
          valueListenable: Gamepad.inUse,
          child: widget.child,
          builder: (context, pad, child) {
            _from = null;
            return Stack(fit: StackFit.passthrough, children: [
              child!,
              // Seen by the mouse first, and lets everything through to what's under it.
              if (pad)
                const Positioned.fill(
                  child: MouseRegion(
                      cursor: SystemMouseCursors.none, opaque: false, hitTestBehavior: HitTestBehavior.translucent),
                ),
              // Right under it, nothing lights up as if pointed at.
              if (pad && _at != null)
                Positioned.fromRect(
                  rect: Rect.fromCircle(center: _at!, radius: 6),
                  child: const MouseRegion(cursor: SystemMouseCursors.none),
                ),
            ]);
          },
        ),
      );
}
