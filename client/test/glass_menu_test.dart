import 'package:beamdisc/widgets/glass_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final count in [3, 80]) {
    testWidgets('a list of $count opens at what is chosen, and picks by tap and by key', (t) async {
      int? got;
      await t.pumpWidget(MaterialApp(
        theme: ThemeData.dark(),
        home: Align(
          alignment: Alignment.bottomLeft,
          child: Material(
            child: GlassMenuButton<int>(
              icon: const Icon(Icons.subtitles_outlined),
              tooltip: 'Subtitles',
              items: [for (var i = 0; i < count; i++) i],
              row: (i) => Row(children: [Expanded(child: Text('Track $i')), const Text('DVD')]),
              selected: (i) => i == count - 2,
              onSelected: (i) => got = i,
            ),
          ),
        ),
      ));
      await t.tap(find.byTooltip('Subtitles'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final at = t.getCenter(find.text('Track ${count - 2}'));
      expect(at.dy, inInclusiveRange(8, 592));
      await t.tapAt(at);
      await t.pumpAndSettle();
      expect(got, count - 2);
      expect(find.text('Track 0'), findsNothing);
      got = null;

      await t.tap(find.byTooltip('Subtitles'));
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(got, 1); // the second from the top
    });
  }
}
