import 'package:flutter/material.dart';

import 'beside_text.dart';

/// What a subtitle track is made of.
enum SubtitleKind {
  dvd('DVD', 'DVD subtitles', Color(0xFFB9C2CC)),
  bluray('Blu-ray', 'Blu-ray subtitles', Color(0xFF56A8FF)),
  svcd('SVCD', 'Super Video CD subtitles', Color(0xFFE3B877)),
  captions('CC', 'Closed captions', Color(0xFFFFFFFF)),
  text('Text', 'Text subtitles', Color(0xFF6FE0A8));

  const SubtitleKind(this.label, this.meaning, this.color);
  final String label;
  final String meaning;
  final Color color;

  /// By mpv's name for the codec, or the server's (for a film it converts). Null: none of these.
  static SubtitleKind? ofCodec(String? codec) => switch (codec) {
        'dvd_subtitle' || 'dvdsub' => dvd,
        'hdmv_pgs_subtitle' || 'pgssub' || 'pgs' => bluray,
        'svcd_subtitle' || 'svcdsub' || 'ogt' => svcd,
        'eia_608' => captions,
        'ass' || 'hdmv_text_subtitle' || 'text' => text,
        _ => null,
      };
}

/// A small sign for it, beside the track's name: a disc and "DVD" or
/// "Blu-ray", the framed "CC", or a speech bubble and "Text". All drawn here;
/// the formats' own logos are trademarks.
class SubtitleBadge extends StatelessWidget {
  const SubtitleBadge(this.kind, {super.key, this.height = 20, this.onLight = false});
  final SubtitleKind kind;
  final double height;

  /// On a white row, as the TV layout's selected one.
  final bool onLight;

  /// As wide for every kind, so that the names line up.
  static double widthFor(double height) => height * 3.9;

  @override
  Widget build(BuildContext context) {
    final color = onLight ? Color.lerp(kind.color, Colors.black, kind == SubtitleKind.captions ? 0.85 : 0.6)! : kind.color;
    final letters = DefaultTextStyle.of(context).style.merge(TextStyle(
      color: color,
      fontSize: height * (kind == SubtitleKind.captions ? 0.74 : 0.62),
      height: 1.15,
      fontWeight: FontWeight.w800,
      letterSpacing: kind == SubtitleKind.captions ? height * 0.06 : 0,
    ));
    return Semantics(
      label: kind.meaning,
      excludeSemantics: true,
      child: SizedBox(
        width: widthFor(height),
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            border: Border.all(color: color, width: height / 14),
            borderRadius: BorderRadius.circular(height * (kind == SubtitleKind.captions ? 0.16 : 0.3)),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: height * 0.2),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (kind != SubtitleKind.captions) ...[
                  CustomPaint(size: Size.square(height * 0.62), painter: _Glyph(kind, color)),
                  SizedBox(width: height * 0.2),
                ],
                // Its capitals in the middle, whatever the font.
                Transform.translate(
                  offset: Offset(0, -capsOffset(letters, TextScaler.noScaling)),
                  child: Text(kind.label, textScaler: TextScaler.noScaling, style: letters),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _Glyph extends CustomPainter {
  const _Glyph(this.kind, this.color);
  final SubtitleKind kind;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width, c = size.center(Offset.zero);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = s * 0.11;
    if (kind != SubtitleKind.text) {
      canvas.drawCircle(c, s * 0.44, line);
      canvas.drawCircle(c, s * 0.13, line);
      return;
    }
    // A speech bubble with two lines of text.
    final bubble = Path()
      ..moveTo(s * 0.18, s * 0.08)
      ..lineTo(s * 0.82, s * 0.08)
      ..quadraticBezierTo(s * 0.96, s * 0.08, s * 0.96, s * 0.22)
      ..lineTo(s * 0.96, s * 0.6)
      ..quadraticBezierTo(s * 0.96, s * 0.74, s * 0.82, s * 0.74)
      ..lineTo(s * 0.46, s * 0.74)
      ..lineTo(s * 0.24, s * 0.96)
      ..lineTo(s * 0.24, s * 0.74)
      ..lineTo(s * 0.18, s * 0.74)
      ..quadraticBezierTo(s * 0.04, s * 0.74, s * 0.04, s * 0.6)
      ..lineTo(s * 0.04, s * 0.22)
      ..quadraticBezierTo(s * 0.04, s * 0.08, s * 0.18, s * 0.08)
      ..close();
    canvas.drawPath(bubble, line..strokeJoin = StrokeJoin.round);
    canvas.drawLine(Offset(s * 0.26, s * 0.31), Offset(s * 0.74, s * 0.31), line);
    canvas.drawLine(Offset(s * 0.26, s * 0.52), Offset(s * 0.58, s * 0.52), line);
  }

  @override
  bool shouldRepaint(_Glyph old) => old.kind != kind || old.color != color;
}
