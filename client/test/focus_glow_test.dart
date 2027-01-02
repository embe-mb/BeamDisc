import 'package:beamdisc/input/arrow_focus.dart';
import 'package:beamdisc/input/focus_glow.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a frame shows what the arrows are on, and glides along', (t) async {
    final a = FocusNode(), b = FocusNode();
    await t.pumpWidget(MaterialApp(
      builder: (_, child) => FocusGlow(child: child!),
      home: Scaffold(
        body: Column(children: [
          FilledButton(focusNode: a, autofocus: true, onPressed: () {}, child: const Text('one')),
          const SizedBox(height: 200),
          FilledButton(focusNode: b, onPressed: () {}, child: const Text('two')),
        ]),
      ),
    ));
    await t.pumpAndSettle();
    final glow = find.descendant(of: find.byType(FocusGlow), matching: find.byType(CustomPaint)).last;
    void around(Finder f) => expect(
        t.renderObject(glow),
        paints
          ..clipRect()
          ..rrect()
          ..rrect()
          ..rrect(rrect: RRect.fromRectAndRadius(t.getRect(f).inflate(3), Radius.circular(t.getRect(f).height / 2 + 3)), color: Colors.white));
    Finder box(FocusNode n) => find.byElementPredicate((e) => e == n.context);

    // Not before it's wanted: someone with a mouse doesn't need it.
    expect(t.renderObject(glow), paintsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(b.hasFocus, isTrue);
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    await t.pumpAndSettle();
    around(box(b));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    // On its way: at neither.
    expect(() => around(box(a)), throwsA(anything));
    expect(() => around(box(b)), throwsA(anything));
    await t.pumpAndSettle();
    around(box(a));

    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(10, 300));
    await mouse.moveTo(const Offset(60, 340));
    await t.pumpAndSettle();
    expect(t.renderObject(glow), paintsNothing);
  });

  testWidgets("OK on a text box brings up a TV's keyboard", (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await t.pumpWidget(MaterialApp(
        builder: (_, child) => ArrowsLeaveText(child: child!),
        home: const Scaffold(body: TextField(autofocus: true)),
      ));
      await t.pump();
      // The system didn't show it as the app started.
      t.testTextInput.hide();
      await t.pump(const Duration(milliseconds: 600));
      expect(t.testTextInput.isVisible, isTrue);
      // Put away with Back, it stays away until OK.
      await t.pump(const Duration(seconds: 3));
      t.testTextInput.hide();
      await t.pump(const Duration(seconds: 3));
      expect(t.testTextInput.isVisible, isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pump();
      expect(t.testTextInput.isVisible, isTrue);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('boxes: the name is inside the frame, the small print is not', (t) async {
    final drop = FocusNode(), text = FocusNode();
    await t.pumpWidget(MaterialApp(
      builder: (_, child) => FocusGlow(child: child!),
      home: Scaffold(
        body: Column(children: [
          DropdownButtonFormField<int>(
            focusNode: drop,
            autofocus: true,
            initialValue: 1,
            decoration: const InputDecoration(labelText: 'Name', helperText: 'Small print', border: OutlineInputBorder()),
            items: const [DropdownMenuItem(value: 1, child: Text('one'))],
            onChanged: (_) {},
          ),
          const SizedBox(height: 60),
          TextField(
            focusNode: text,
            decoration: const InputDecoration(labelText: 'Other', helperText: 'More print', border: OutlineInputBorder()),
          ),
        ]),
      ),
    ));
    await t.pumpAndSettle();
    FocusGlow.keys.value = true;
    await t.pumpAndSettle();
    final glow = find.descendant(of: find.byType(FocusGlow), matching: find.byType(CustomPaint)).last;
    Rect frame() {
      late Rect r;
      expect(
          t.renderObject(glow),
          paints
            ..something((m, a) {
              if (m != #drawRRect || (a[1] as Paint).color != Colors.white) return false;
              r = (a[0] as RRect).outerRect;
              return true;
            }));
      return r;
    }

    for (final (node, name, print) in [(drop, 'Name', 'Small print'), (text, 'Other', 'More print')]) {
      node.requestFocus();
      await t.pumpAndSettle();
      await t.pump();
      expect(frame().top, lessThan(t.getRect(find.text(name)).top + 1), reason: name);
      expect(frame().bottom, lessThan(t.getRect(find.text(print)).top + 1), reason: print);
    }
    FocusGlow.keys.value = false;
  });
}
