import 'dart:math';

import 'package:flutter/widgets.dart';

/// The loading sign: the launcher icon's disc, spinning up. Its play mark and
/// letters stand still while the disc's colours turn underneath; a beam of
/// light leaves the play mark's tip, runs out between the B and the D and
/// once around the rim.
///
/// It only repaints itself (one small canvas, on every frame of the screen).
class LoadingDisc extends StatefulWidget {
  const LoadingDisc({super.key, this.size = 96});

  final double size;

  @override
  State<LoadingDisc> createState() => _LoadingDiscState();
}

class _LoadingDiscState extends State<LoadingDisc> with TickerProviderStateMixin {
  late final _turn = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))..repeat();
  late final _appear = AnimationController(vsync: this, duration: const Duration(milliseconds: 250))..forward();

  @override
  void dispose() {
    _turn.dispose();
    _appear.dispose();
    super.dispose();
  }

  // Both made by build/make_icons.py.
  static Widget _picture(String name) =>
      Image.asset('assets/brand/logo_$name.png', filterQuality: FilterQuality.medium, excludeFromSemantics: true);

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Loading',
        child: FadeTransition(
          opacity: _appear,
          child: RepaintBoundary(
            child: SizedBox.square(
              dimension: widget.size,
              child: Stack(fit: StackFit.expand, children: [
                const Padding(
                  padding: EdgeInsets.all(1),
                  child: DecoratedBox(decoration: BoxDecoration(color: Color(0xFF757575), shape: BoxShape.circle)),
                ),
                RotationTransition(turns: _turn, child: _picture('sheen')),
                CustomPaint(painter: _BeamPainter(_turn), child: _picture('marks')),
              ]),
            ),
          ),
        ),
      );
}

/// Where the beam is at [t] (0..1 through a turn). The out-run: how far its
/// tail and head are from the disc's middle (0) to the rim (1). Then the rim:
/// the same around it. Both start and end at nothing, so the loop has no seam.
({double tail, double head, double rimTail, double rimHead}) beamAt(double t) {
  double part(double from, double to) => ((t - from) / (to - from)).clamp(0.0, 1.0);
  return (
    tail: Curves.easeIn.transform(part(0.10, 0.30)),
    head: Curves.easeIn.transform(part(0.0, 0.20)),
    rimTail: Curves.easeInOut.transform(part(0.36, 1.0)),
    rimHead: Curves.easeInOut.transform(part(0.20, 0.86)),
  );
}

class _BeamPainter extends CustomPainter {
  _BeamPainter(this.turn) : super(repaint: turn);

  final Animation<double> turn;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    canvas.translate(c.dx, c.dy);
    final b = beamAt(turn.value);
    final line = r * .06;
    // It runs through the middle of the gap between the letters.
    if (b.head > b.tail) {
      final from = Offset(b.tail * r * .94, 0), to = Offset(b.head * r * .94, 0);
      for (final (width, alpha) in [(line * 2.6, .25), (line, 1.0)]) {
        canvas.drawLine(from, to, _light(width, alpha));
      }
    }
    if (b.rimHead > b.rimTail) {
      final rim = Rect.fromCircle(center: Offset.zero, radius: r * .94);
      for (final (width, alpha) in [(line * 2.6, .25), (line, 1.0)]) {
        canvas.drawArc(rim, b.rimTail * 2 * pi, (b.rimHead - b.rimTail) * 2 * pi, false, _light(width, alpha));
      }
    }
  }

  static Paint _light(double width, double alpha) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = width
    ..color = Color.fromRGBO(255, 255, 255, alpha);

  @override
  bool shouldRepaint(_BeamPainter old) => old.turn != turn;
}
