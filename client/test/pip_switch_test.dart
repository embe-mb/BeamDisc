import 'package:beamdisc/widgets/pip_switch.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('picture-in-picture is offered now and then, until it was tried', () {
    final o = PipOffers()..enabled = true;
    expect(o.offer(const Duration(minutes: 1)), isTrue);
    expect(o.offer(const Duration(minutes: 5)), isFalse);
    expect(o.offer(const Duration(minutes: 12)), isTrue);
    expect(o.offer(const Duration(minutes: 1)), isTrue); // gone back
    expect(o.offer(const Duration(minutes: 40)), isFalse); // often enough
    final tried = PipOffers()..enabled = true..accepted();
    expect(tried.offer(const Duration(minutes: 1)), isFalse);
    final off = PipOffers()..enabled = true..declined();
    expect(off.offer(const Duration(minutes: 1)), isFalse);
    expect(PipOffers().offer(Duration.zero), isFalse); // only when asked for
  });

  test("a badge's place is read, or there is none", () {
    expect(boxOf('0.1,0.2,0.3,0.4'), const Rect.fromLTRB(0.1, 0.2, 0.3, 0.4));
    expect(boxOf(''), isNull);
    expect(boxOf(null), isNull);
    expect(boxOf('0.1,x,0.3,0.4'), isNull);
  });

  testWidgets('the offer can be pressed only while it shows', (t) async {
    var n = 0;
    for (final shown in [false, true]) {
      await t.pumpWidget(MaterialApp(home: Center(child: PipOffer(shown: shown, hint: 'I', onPressed: () => n++))));
      await t.pumpAndSettle();
      await t.tap(find.byType(PipOffer), warnIfMissed: false);
      expect(n, shown ? 1 : 0);
    }
  });

  testWidgets('the picture-in-picture switch fits a narrow phone and shows its state', (t) async {
    var on = false;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 280, // 320 wide, less the bar's edges
            child: StatefulBuilder(
              builder: (_, set) => Row(children: [
                const Text('1:10:11', style: TextStyle(fontSize: 13)),
                Expanded(child: Center(child: PipSwitch(on: on, onPressed: () => set(() => on = !on)))),
                const Text('-1:54:33', style: TextStyle(fontSize: 13)),
              ]),
            ),
          ),
        ),
      ),
    ));
    expect(t.takeException(), isNull);
    expect(find.byIcon(Icons.picture_in_picture_outlined), findsOneWidget);
    await t.tap(find.byType(PipSwitch));
    await t.pumpAndSettle();
    expect(on, isTrue);
    expect(find.byIcon(Icons.picture_in_picture), findsOneWidget);
  });

  testWidgets("a desktop's switch takes the room its toolbar allows for", (t) async {
    for (final named in [true, false]) {
      await t.pumpWidget(MaterialApp(
        home: Scaffold(body: Center(child: PipSwitch(on: true, dense: true, named: named, tip: 'tip', onPressed: () {}))),
      ));
      expect(find.text('Picture-in-picture'), named ? findsOneWidget : findsNothing);
      if (!named) expect(t.getSize(find.byType(PipSwitch)).width, lessThanOrEqualTo(40));
    }
  });
}
