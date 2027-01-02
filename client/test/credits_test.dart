import 'package:beamdisc/screens/credits.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('every idea can be reached with a remote, on a small screen', (t) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(700, 360);
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: CreditsScreen()));
    await t.pumpAndSettle();
    for (var i = 1; i < credits.length; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
    }
    final last = find.text(credits.last.idea);
    expect(last, findsOneWidget);
    expect(t.getRect(last).bottom, lessThan(360));
    final at = find.byWidget(FocusManager.instance.primaryFocus!.context!.widget);
    expect(find.descendant(of: at, matching: last), findsOneWidget);
    expect(find.descendant(of: at, matching: find.text(credits.first.idea)), findsNothing);
  });
}
