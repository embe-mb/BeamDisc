import 'package:beamdisc/input/arrow_focus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('any remote shows what it is on, until the screen is touched', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
    await t.pumpWidget(const MaterialApp(home: PointerHider(child: Scaffold(body: Text('x')))));
    await t.sendKeyEvent(LogicalKeyboardKey.keyA);
    expect(FocusManager.instance.highlightStrategy, FocusHighlightStrategy.automatic);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.highlightStrategy, FocusHighlightStrategy.alwaysTraditional);
    await t.tap(find.text('x'));
    expect(FocusManager.instance.highlightStrategy, FocusHighlightStrategy.automatic);
    debugDefaultTargetPlatformOverride = null;
  });
}
