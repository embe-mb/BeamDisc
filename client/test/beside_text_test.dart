import 'package:beamdisc/widgets/beside_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets("what's beside text is level with its capitals", (t) async {
    const style = TextStyle(fontSize: 20);
    for (final scale in [1.0, 1.5]) {
      await t.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(devicePixelRatio: 4, textScaler: TextScaler.linear(scale)),
          child: const Center(
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text('H', style: style),
              BesideText(style: style, child: SizedBox(key: Key('sign'), width: 40, height: 15)),
            ]),
          ),
        ),
      ));
      final text = t.renderObject<RenderBox>(find.text('H'));
      final line = TextPainter(
          text: TextSpan(text: 'H', style: DefaultTextStyle.of(t.element(find.text('H'))).style.merge(style)),
          textDirection: TextDirection.ltr,
          textScaler: TextScaler.linear(scale))
        ..layout();
      final caps = text.localToGlobal(Offset.zero).dy + line.computeLineMetrics().first.baseline - 20 * scale * 0.355;
      expect(t.getCenter(find.byKey(const Key('sign'))).dy, closeTo(caps, 0.2), reason: 'at $scale');
      line.dispose();
    }
  });
}
