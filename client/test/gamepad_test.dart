import 'dart:io' show Platform;

import 'package:beamdisc/input/gamepad.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(int n) => Duration(milliseconds: n);

void main() {
  group('PadTranslator', () {
    test('a button press is one down and one up', () {
      final t = PadTranslator();
      final down = t.update(const PadState(PadState.a), ms(0));
      expect(down.single, isA<KeyDownEvent>());
      expect(down.single.logicalKey, LogicalKeyboardKey.gameButtonA);
      expect(t.update(const PadState(PadState.a), ms(2000)), isEmpty, reason: 'buttons do not repeat');
      final up = t.update(PadState.idle, ms(2016));
      expect(up.single, isA<KeyUpEvent>());
    });

    test('a held d-pad repeats like a keyboard arrow', () {
      final t = PadTranslator();
      expect(t.update(const PadState(PadState.dpadDown), ms(0)).single, isA<KeyDownEvent>());
      expect(t.update(const PadState(PadState.dpadDown), ms(300)), isEmpty);
      final r = t.update(const PadState(PadState.dpadDown), ms(460));
      expect(r.single, isA<KeyRepeatEvent>());
      expect(r.single.logicalKey, LogicalKeyboardKey.arrowDown);
      expect(t.update(const PadState(PadState.dpadDown), ms(520)), isEmpty);
      expect(t.update(const PadState(PadState.dpadDown), ms(590)).single, isA<KeyRepeatEvent>());
    });

    test('the stick is an arrow past the dead zone, one direction at a time', () {
      final t = PadTranslator();
      expect(t.update(const PadState(0, stickX: 9000), ms(0)), isEmpty);
      final e = t.update(const PadState(0, stickX: 30000, stickY: 21000), ms(16));
      expect(e.single.logicalKey, LogicalKeyboardKey.arrowRight);
      final turn = t.update(const PadState(0, stickX: 1000, stickY: -30000), ms(32));
      expect(turn.map((e) => (e.runtimeType, e.logicalKey)), [
        (KeyUpEvent, LogicalKeyboardKey.arrowRight),
        (KeyDownEvent, LogicalKeyboardKey.arrowDown),
      ]);
    });

    test('triggers press past half way', () {
      final t = PadTranslator();
      expect(t.update(const PadState(0, rightTrigger: 60), ms(0)), isEmpty);
      expect(t.update(const PadState(0, rightTrigger: 200), ms(16)).single.logicalKey, LogicalKeyboardKey.gameButtonRight2);
    });

    test('letting go of everything releases every key', () {
      final t = PadTranslator();
      t.update(const PadState(PadState.a | PadState.leftShoulder | PadState.dpadLeft), ms(0));
      final up = t.update(PadState.idle, ms(16));
      expect(up.length, 3);
      expect(up.every((e) => e is KeyUpEvent), isTrue);
    });
  });

  group('dispatchKeyToFocus', () {
    testWidgets('reaches the focused widget\'s key handler', (tester) async {
      LogicalKeyboardKey? got;
      final node = FocusNode();
      await tester.pumpWidget(MaterialApp(
        home: Focus(
          focusNode: node,
          autofocus: true,
          onKeyEvent: (_, e) {
            got = e.logicalKey;
            return KeyEventResult.handled;
          },
          child: const SizedBox(),
        ),
      ));
      await tester.pump();
      final r = dispatchKeyToFocus(KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.gameButtonX, logicalKey: LogicalKeyboardKey.gameButtonX, timeStamp: Duration.zero));
      expect(r, KeyEventResult.handled);
      expect(got, LogicalKeyboardKey.gameButtonX);
    });

    testWidgets('A presses the focused button, the d-pad moves focus', (tester) async {
      var pressed = '';
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(children: [
            TextButton(autofocus: true, onPressed: () => pressed = 'one', child: const Text('one')),
            TextButton(onPressed: () => pressed = 'two', child: const Text('two')),
          ]),
        ),
      ));
      await tester.pump();
      dispatchKeyToFocus(KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowDown, logicalKey: LogicalKeyboardKey.arrowDown, timeStamp: Duration.zero));
      await tester.pump();
      dispatchKeyToFocus(KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.gameButtonA, logicalKey: LogicalKeyboardKey.gameButtonA, timeStamp: Duration.zero));
      await tester.pump();
      expect(pressed, 'two');
    });

    testWidgets('B goes back a page', (tester) async {
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: const Text('home')));
      nav.currentState!.push(MaterialPageRoute(
          builder: (_) => const Scaffold(body: Focus(autofocus: true, child: Text('page')))));
      await tester.pumpAndSettle();
      expect(find.text('page'), findsOneWidget);
      dispatchKeyToFocus(KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.gameButtonB, logicalKey: LogicalKeyboardKey.gameButtonB, timeStamp: Duration.zero));
      await tester.pumpAndSettle();
      expect(find.text('page'), findsNothing);
    });
  });

  test('XInput loads on Windows and answers for every slot', () {
    final x = XInput.open();
    expect(x, isNotNull);
    for (var i = 0; i < 4; i++) {
      x!.read(i); // a pad or null; either way no crash
    }
  }, skip: !Platform.isWindows);
}
