import 'package:beamdisc/widgets/chapter_timeline.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<(List<bool>, List<Duration>)> show(WidgetTester tester) async {
    final holds = <bool>[];
    final seeks = <Duration>[];
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SizedBox(
          width: 400,
          child: ChapterTimeline(
            position: Duration.zero,
            duration: const Duration(seconds: 400),
            chapters: const [],
            onSeek: seeks.add,
            onHold: holds.add,
          ),
        ),
      ),
    ));
    return (holds, seeks);
  }

  testWidgets('the bar is held from touch to lift, moving or still', (tester) async {
    final (holds, seeks) = await show(tester);
    final left = tester.getTopLeft(find.byType(ChapterTimeline));
    final g = await tester.startGesture(left + const Offset(100, 10));
    await tester.pump(const Duration(milliseconds: 200));
    expect(holds, [true]);
    expect(find.text('01:40'), findsOneWidget); // the time under the finger, before it moves
    await tester.pump(const Duration(seconds: 10)); // held still
    await g.moveBy(const Offset(50, 0));
    await tester.pump(const Duration(seconds: 10));
    await g.moveBy(const Offset(50, 0));
    await tester.pump();
    expect(holds, [true]);
    expect(seeks, isEmpty); // seeks once, on release
    await g.up();
    await tester.pump();
    expect(holds, [true, false]);
    expect(seeks, [const Duration(seconds: 200)]);
    expect(find.textContaining(':'), findsNothing); // the tag went with the finger
  });

  testWidgets('a touch reported as a hover leaves no tag behind', (tester) async {
    await show(tester);
    final at = tester.getCenter(find.byType(ChapterTimeline));
    for (final (kind, tag) in [(PointerDeviceKind.touch, findsNothing), (PointerDeviceKind.mouse, findsOneWidget)]) {
      tester.binding.handlePointerEvent(PointerHoverEvent(position: at, kind: kind));
      await tester.pump();
      expect(find.text('03:20'), tag);
    }
  });

  testWidgets('the tag names the chapter when the disc does, and stays on the bar', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SizedBox(
          width: 400,
          child: ChapterTimeline(
            position: Duration.zero,
            duration: const Duration(seconds: 400),
            chapters: const [Duration.zero, Duration(seconds: 100), Duration(seconds: 200)],
            names: const ['The Start', '', 'A very long chapter name that has no hope of fitting in the tag at all'],
            onSeek: (_) {},
          ),
        ),
      ),
    ));
    final bar = tester.getRect(find.byType(ChapterTimeline));
    final g = await tester.startGesture(bar.topLeft + const Offset(2, 10));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('The Start'), findsOneWidget);
    expect(find.text('Chapter 1 · 00:02'), findsOneWidget);
    expect(tester.getRect(find.text('The Start')).left, greaterThanOrEqualTo(bar.left));
    await g.moveTo(bar.topLeft + const Offset(150, 10));
    await tester.pump();
    expect(find.text('Chapter 2'), findsOneWidget); // no name: as before
    expect(find.text('02:30'), findsOneWidget);
    await g.moveTo(bar.topLeft + const Offset(398, 10));
    await tester.pump();
    expect(find.textContaining('A very long'), findsOneWidget);
    expect(tester.getRect(find.textContaining('A very long')).right, lessThanOrEqualTo(bar.right));
    await g.up();
  });

  testWidgets('taken away under the finger, the bar lets go', (tester) async {
    final (holds, _) = await show(tester);
    await tester.startGesture(tester.getCenter(find.byType(ChapterTimeline)));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(holds, [true, false]);
  });
}
