import 'package:beamdisc/widgets/colour_keys.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('an HD DVD has them as A to D, a Blu-ray as colours', (t) async {
    final got = <String>[];
    Future<void> show(bool letters) =>
        t.pumpWidget(MaterialApp(home: Center(child: ColourKeys(letters: letters, onPressed: got.add))));
    await show(true);
    await t.tap(find.text('B'));
    expect(got, ['green']);
    expect(find.byTooltip('D button'), findsOneWidget);
    await show(false);
    expect(find.text('B'), findsNothing);
    await t.tap(find.byTooltip('Green button'));
    expect(got, ['green', 'green']);
  });
}
