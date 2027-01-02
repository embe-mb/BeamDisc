import 'package:flutter/material.dart';

/// How far below the middle of a line of text the middle of its capitals is.
/// Fonts leave different room above and below their letters, so what's
/// centred on the line can look too high or low beside the words.
double capsOffset(TextStyle style, TextScaler scaler) {
  final p = TextPainter(text: TextSpan(text: 'H', style: style), textDirection: TextDirection.ltr, textScaler: scaler)..layout();
  final line = p.computeLineMetrics().first;
  final height = p.height;
  p.dispose();
  // Capitals are seven tenths of the letter size, near enough, in the fonts used.
  return line.baseline - scaler.scale(style.fontSize ?? 14) * 0.355 - height / 2;
}

/// Puts [child] level with the capitals of the text it's centred beside.
class BesideText extends StatelessWidget {
  const BesideText({super.key, this.style, required this.child});

  /// The text's. What it leaves out is as around here.
  final TextStyle? style;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final by = capsOffset(DefaultTextStyle.of(context).style.merge(style), MediaQuery.textScalerOf(context));
    // Whole pixels, or thin lines blur.
    return Transform.translate(offset: Offset(0, (by * dpr).round() / dpr), child: child);
  }
}
