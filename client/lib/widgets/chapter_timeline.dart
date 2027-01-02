import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../input/focus_glow.dart';

/// A seek bar cut into the title's chapters: one segment per
/// chapter with a small gap between them. Hovering (mouse), dragging (touch)
/// or focusing it (remote) shows a tag above the cursor with the chapter and
/// the time there. The seek happens when the drag ends, not on every move:
/// a disc is read over the network and each seek costs a round trip.
class ChapterTimeline extends StatefulWidget {
  const ChapterTimeline({
    super.key,
    required this.position,
    required this.duration,
    required this.chapters,
    required this.onSeek,
    this.names = const [],
    this.onHold,
    this.height = 28,
    this.thickness = 4,
    this.color = Colors.white,
    this.trackColor,
    this.tagScale = 1,
    this.focusNode,
    this.keyStep = const Duration(seconds: 10),
  });

  final Duration position;
  final Duration duration;

  /// Where each chapter starts (the first is usually zero). Empty: one segment.
  final List<Duration> chapters;
  final ValueChanged<Duration> onSeek;

  /// The chapters' names, where the disc gives them (see [nameOf]).
  final List<String> names;

  /// True when a finger or mouse button goes down on the bar, false when it
  /// lifts: whatever shows the bar must keep it there in between, moving or
  /// not.
  final ValueChanged<bool>? onHold;

  /// Height of the touch/hover area; the bar is drawn in its middle.
  final double height;
  final double thickness;
  final Color color;

  /// The unplayed part. Default: [color], faded.
  final Color? trackColor;

  /// Bigger tags for TVs.
  final double tagScale;

  /// When given, the bar can take focus (remote): left/right seek by [keyStep].
  final FocusNode? focusNode;
  final Duration keyStep;

  /// The chapter at [t], 0-based, or -1 when there are none.
  static int chapterAt(List<Duration> chapters, Duration t) {
    var i = -1;
    for (var n = 0; n < chapters.length; n++) {
      if (chapters[n] <= t) i = n;
    }
    return chapters.isEmpty ? -1 : (i < 0 ? 0 : i);
  }

  /// The name of chapter [i] (0-based), or null when the disc gives none.
  static String? nameOf(List<String> names, int i) =>
      i >= 0 && i < names.length && names[i].isNotEmpty ? names[i] : null;

  static String formatTime(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  @override
  State<ChapterTimeline> createState() => _ChapterTimelineState();
}

class _ChapterTimelineState extends State<ChapterTimeline> {
  double? _hoverX; // mouse over the bar
  double? _dragX; // finger or mouse button down
  bool _focused = false;
  bool _held = false;

  void _hold(bool down) {
    if (down == _held) return;
    _held = down;
    widget.onHold?.call(down);
  }

  @override
  void dispose() {
    // Taken away under the finger (the disc went to a menu).
    final told = widget.onHold;
    if (_held && told != null) scheduleMicrotask(() => told(false));
    super.dispose();
  }

  double get _ms => widget.duration.inMilliseconds.toDouble();

  Duration _timeAt(double x, double width) {
    if (width <= 0 || _ms <= 0) return Duration.zero;
    return Duration(milliseconds: (x.clamp(0, width) / width * _ms).round());
  }

  void _seekBy(Duration d) {
    var t = widget.position + d;
    if (t < Duration.zero) t = Duration.zero;
    if (t > widget.duration) t = widget.duration;
    widget.onSeek(t);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth;
      final active = _dragX != null || _hoverX != null || _focused;
      // Where the tag points: the drag, else the mouse, else (focused) the
      // playing position.
      final tagX = _dragX ?? _hoverX ?? (_focused && _ms > 0 ? widget.position.inMilliseconds / _ms * w : null);
      final shown = _dragX != null ? _timeAt(_dragX!, w) : widget.position;

      Widget bar = MouseRegion(
        cursor: SystemMouseCursors.click,
        onHover: (e) {
          // Android reports a touch as a hover first, and never as leaving:
          // the tag stayed behind after the finger lifted.
          if (e.kind != PointerDeviceKind.mouse && e.kind != PointerDeviceKind.stylus) return;
          setState(() => _hoverX = e.localPosition.dx);
        },
        onExit: (_) => setState(() => _hoverX = null),
        child: Listener(
          onPointerDown: (_) => _hold(true),
          onPointerUp: (_) => _hold(false),
          onPointerCancel: (_) => _hold(false),
          child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // The tag shows from the first touch, before the finger moves.
          onHorizontalDragDown: (e) => setState(() => _dragX = e.localPosition.dx),
          onHorizontalDragStart: (e) => setState(() => _dragX = e.localPosition.dx),
          onHorizontalDragUpdate: (e) => setState(() => _dragX = e.localPosition.dx),
          onHorizontalDragEnd: (_) {
            if (_dragX != null) widget.onSeek(_timeAt(_dragX!, w));
            setState(() => _dragX = null);
          },
          onHorizontalDragCancel: () => setState(() => _dragX = null),
          onTapUp: (e) => widget.onSeek(_timeAt(e.localPosition.dx, w)),
          child: SizedBox(
            height: widget.height,
            width: w,
            child: CustomPaint(
              painter: _TimelinePainter(
                position: shown,
                duration: widget.duration,
                chapters: widget.chapters,
                thickness: active ? widget.thickness * 1.6 : widget.thickness,
                color: widget.color,
                trackColor: widget.trackColor ?? widget.color.withValues(alpha: 0.3),
                showThumb: active || _dragX != null,
                highlightX: _dragX ?? _hoverX,
              ),
            ),
          ),
        ),
        ),
      );

      if (widget.focusNode != null) {
        bar = Focus(
          focusNode: widget.focusNode,
          onFocusChange: (f) => setState(() => _focused = f),
          onKeyEvent: (_, e) {
            if (e is KeyUpEvent) return KeyEventResult.ignored;
            if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
              _seekBy(-widget.keyStep);
              return KeyEventResult.handled;
            }
            if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
              _seekBy(widget.keyStep);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: GlowHere(child: bar),
        );
      }

      return Stack(clipBehavior: Clip.none, children: [
        bar,
        if (tagX != null && _ms > 0) _tag(tagX.clamp(0, w), w),
      ]);
    });
  }

  Widget _tag(double x, double width) {
    final t = _timeAt(x, width);
    final ch = ChapterTimeline.chapterAt(widget.chapters, t);
    final name = ChapterTimeline.nameOf(widget.names, ch);
    final s = widget.tagScale;
    final number = ch >= 0 ? 'Chapter ${ch + 1}' : null;
    final time = ChapterTimeline.formatTime(t);
    return Positioned(
      left: 0,
      right: 0,
      bottom: widget.height - 2,
      height: 80 * s,
      child: IgnorePointer(
        child: CustomSingleChildLayout(
          delegate: _TagPlace(x),
          child: Container(
            constraints: BoxConstraints(maxWidth: 280 * s),
            padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 5 * s),
            decoration: BoxDecoration(color: const Color(0xE6202020), borderRadius: BorderRadius.circular(6 * s)),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (name != null || number != null)
                Text(name ?? number!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white, fontSize: 13 * s, fontWeight: FontWeight.w600)),
              Text(name != null ? '$number · $time' : time,
                  maxLines: 1, style: TextStyle(color: Colors.white70, fontSize: 12 * s)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Sits the tag on the bar, centred on the cursor but never past the ends.
class _TagPlace extends SingleChildLayoutDelegate {
  _TagPlace(this.x);

  final double x;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size child) {
    final room = size.width - child.width;
    return Offset((x - child.width / 2).clamp(0, room > 0 ? room : 0), size.height - child.height);
  }

  @override
  bool shouldRelayout(_TagPlace o) => o.x != x;
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter({
    required this.position,
    required this.duration,
    required this.chapters,
    required this.thickness,
    required this.color,
    required this.trackColor,
    required this.showThumb,
    required this.highlightX,
  });

  final Duration position;
  final Duration duration;
  final List<Duration> chapters;
  final double thickness;
  final Color color;
  final Color trackColor;
  final bool showThumb;
  final double? highlightX;

  static const _gap = 3.0;

  @override
  void paint(Canvas canvas, Size size) {
    final ms = duration.inMilliseconds.toDouble();
    if (ms <= 0) return;
    final w = size.width, cy = size.height / 2;
    final played = (position.inMilliseconds / ms).clamp(0.0, 1.0) * w;

    // Segment boundaries in pixels.
    final starts = <double>[0];
    for (final c in chapters) {
      final x = c.inMilliseconds / ms * w;
      if (x > starts.last + _gap * 2 && x < w - _gap * 2) starts.add(x);
    }
    final bg = Paint()..color = trackColor;
    final fg = Paint()..color = color;
    for (var i = 0; i < starts.length; i++) {
      final a = starts[i] + (i == 0 ? 0 : _gap / 2);
      final b = (i + 1 < starts.length ? starts[i + 1] : w) - (i + 1 < starts.length ? _gap / 2 : 0);
      if (b <= a) continue;
      // The segment under the mouse grows.
      final hot =
          highlightX != null && highlightX! >= starts[i] && (i + 1 >= starts.length || highlightX! < starts[i + 1]);
      final t = hot ? thickness * 1.4 : thickness;
      final r = Radius.circular(t / 2);
      canvas.drawRRect(RRect.fromLTRBR(a, cy - t / 2, b, cy + t / 2, r), bg);
      if (played > a) {
        canvas.drawRRect(RRect.fromLTRBR(a, cy - t / 2, played.clamp(a, b), cy + t / 2, r), fg);
      }
    }
    if (showThumb) canvas.drawCircle(Offset(played, cy), thickness * 1.6, fg);
  }

  @override
  bool shouldRepaint(_TimelinePainter o) =>
      o.position != position ||
      o.duration != duration ||
      o.chapters != chapters ||
      o.thickness != thickness ||
      o.showThumb != showThumb ||
      o.highlightX != highlightX ||
      o.color != color ||
      o.trackColor != trackColor;
}
