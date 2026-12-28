import 'package:beamdisc/widgets/loading_disc.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the beam starts and ends at nothing, and never runs backwards', () {
    for (final t in [0.0, 1.0]) {
      final b = beamAt(t);
      expect(b.head - b.tail, 0);
      expect(b.rimHead - b.rimTail, 0);
    }
    var last = beamAt(0);
    for (var i = 1; i <= 144; i++) {
      final b = beamAt(i / 144);
      expect(b.head >= b.tail && b.rimHead >= b.rimTail, isTrue);
      expect(b.head >= last.head && b.rimHead >= last.rimHead && b.rimTail >= last.rimTail, isTrue);
      last = b;
    }
  });

  testWidgets('it keeps moving and says what it is', (t) async {
    await t.pumpWidget(const Directionality(textDirection: TextDirection.ltr, child: Center(child: LoadingDisc())));
    await t.pump(const Duration(seconds: 1));
    expect(t.hasRunningAnimations, isTrue);
    expect(find.bySemanticsLabel('Loading'), findsOneWidget);
  });
}
