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

  group('padStateFromSdl', () {
    List<bool> pressed(Set<int> which) => List.generate(15, which.contains);
    List<int> axes({int lx = 0, int ly = 0, int lt = 0, int rt = 0}) => [lx, ly, 0, 0, lt, rt];

    test('face buttons: west is X and north is Y', () {
      expect(padStateFromSdl(pressed({0}), axes()).buttons, PadState.a);
      expect(padStateFromSdl(pressed({1}), axes()).buttons, PadState.b);
      expect(padStateFromSdl(pressed({2}), axes()).buttons, PadState.x);
      expect(padStateFromSdl(pressed({3}), axes()).buttons, PadState.y);
    });

    test('menu buttons, shoulders, sticks and d-pad map to their bits', () {
      final s = padStateFromSdl(pressed({4, 6, 7, 8, 9, 10, 11, 12, 13, 14}), axes());
      expect(
          s.buttons,
          PadState.back |
              PadState.start |
              PadState.leftThumb |
              PadState.rightThumb |
              PadState.leftShoulder |
              PadState.rightShoulder |
              PadState.dpadUp |
              PadState.dpadDown |
              PadState.dpadLeft |
              PadState.dpadRight);
    });

    test('the guide button is the Mode key', () {
      final s = padStateFromSdl(pressed({5}), axes());
      expect(s.buttons, PadState.guide);
      final e = PadTranslator().update(s, Duration.zero);
      expect(e.single.logicalKey, LogicalKeyboardKey.gameButtonMode);
    });

    test('stick up is positive, as XInput has it', () {
      expect(padStateFromSdl(pressed({}), axes(ly: -32768)).stickY, 32767);
      expect(padStateFromSdl(pressed({}), axes(ly: 32767)).stickY, -32767);
      expect(padStateFromSdl(pressed({}), axes(lx: -32768)).stickX, -32768);
      final up = PadTranslator().update(padStateFromSdl(pressed({}), axes(ly: -30000)), Duration.zero);
      expect(up.single.logicalKey, LogicalKeyboardKey.arrowUp);
    });

    test('triggers scale from 0–32767 to 0–255', () {
      expect(padStateFromSdl(pressed({}), axes(lt: 32767)).leftTrigger, 255);
      expect(padStateFromSdl(pressed({}), axes(rt: 16384)).rightTrigger, 127);
      expect(padStateFromSdl(pressed({}), axes(lt: -5)).leftTrigger, 0);
    });

    test('short lists read as released', () {
      expect(padStateFromSdl(const [true], const []).buttons, PadState.a);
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
