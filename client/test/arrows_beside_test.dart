import 'package:beamdisc/input/arrow_focus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A page with a narrow button, something off to the side under it, and two
/// columns below: what a disc's page looks like.
void main() {
  testWidgets('Down and Up stop at what is off to the side', (t) async {
    final nodes = {for (final n in ['play', 'icon', 'files', 'left1', 'left2', 'right1', 'right2']) n: FocusNode(debugLabel: n)};
    Widget b(String n, double x, double y, double w) => Positioned(
        left: x, top: y, width: w, height: 30,
        child: TextButton(focusNode: nodes[n], autofocus: n == 'play', onPressed: () {}, child: Text(n)));
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CenteredFocus(
          child: SingleChildScrollView(
            child: SizedBox(width: 800, height: 590, child: Stack(children: [
              b('play', 300, 10, 80), b('icon', 620, 100, 150), b('files', 640, 150, 110),
              b('left1', 0, 250, 390), b('left2', 0, 350, 390), b('right1', 400, 250, 390), b('right2', 400, 290, 390),
            ])),
          ),
        ),
      ),
    ));
    await t.pumpAndSettle();
    final got = <String>[];
    Future<void> press(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.pumpAndSettle();
      got.add(nodes.entries.firstWhere((e) => e.value.hasPrimaryFocus).key);
    }

    for (var i = 0; i < 3; i++) {
      await press(LogicalKeyboardKey.arrowDown);
    }
    expect(got, ['icon', 'files', 'right1']);
    got.clear();
    for (var i = 0; i < 3; i++) {
      await press(LogicalKeyboardKey.arrowUp);
    }
    expect(got, ['files', 'icon', 'play']);
    // A column stays a column.
    got.clear();
    nodes['left1']!.requestFocus();
    await t.pumpAndSettle();
    await press(LogicalKeyboardKey.arrowDown);
    expect(got, ['left2']);
  });

  testWidgets('the tabs under a button are not skipped, nor on the way back', (t) async {
    final nodes = {for (final n in ['search', 'home', 'tab1', 'tab2', 'card1', 'card4']) n: FocusNode(debugLabel: n)};
    Widget b(String n, double w) => SizedBox(
        width: w, height: 40, child: TextButton(focusNode: nodes[n], autofocus: n == 'search', onPressed: () {}, child: Text(n)));
    void focus(FocusNode n, {alignment, alignmentPolicy, curve, duration}) => n.requestFocus();
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CenteredFocus(
          child: Column(children: [
            Row(children: [const Spacer(), b('search', 50), const SizedBox(width: 20)]),
            Row(children: [b('home', 80), b('tab1', 80), b('tab2', 80)]),
            Expanded(
              child: FocusTraversalGroup(
                policy: NoSkipPolicy(requestFocusCallback: focus),
                child: ListView(children: [Row(children: [b('card1', 120), const SizedBox(width: 500), b('card4', 120)])]),
              ),
            ),
          ]),
        ),
      ),
    ));
    await t.pumpAndSettle();
    final got = <String>[];
    Future<void> press(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.pumpAndSettle();
      got.add(nodes.entries.firstWhere((e) => e.value.hasPrimaryFocus).key);
    }

    await press(LogicalKeyboardKey.arrowDown);
    expect(got.last, 'tab2');
    await press(LogicalKeyboardKey.arrowDown);
    expect(got.last, startsWith('card'));
    nodes['card4']!.requestFocus();
    await t.pumpAndSettle();
    await press(LogicalKeyboardKey.arrowUp);
    expect(got.last, 'tab2');
    await press(LogicalKeyboardKey.arrowUp);
    expect(got.last, 'search');
  });

  testWidgets("a row's own buttons are to its right", (t) async {
    final rows = [for (var i = 0; i < 2; i++) FocusNode()], button = FocusNode();
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CenteredFocus(
          child: ListView(children: [
            for (var i = 0; i < 2; i++)
              RowWithButtons(
                row: ListTile(focusNode: rows[i], autofocus: i == 0, title: Text('$i'), onTap: () {}),
                buttons: [if (i == 0) IconButton(focusNode: button, onPressed: () {}, icon: const Icon(Icons.info))],
              ),
          ]),
        ),
      ),
    ));
    await t.pumpAndSettle();
    for (final (key, to) in [
      (LogicalKeyboardKey.arrowRight, button),
      (LogicalKeyboardKey.arrowLeft, rows[0]),
      (LogicalKeyboardKey.arrowDown, rows[1]),
      (LogicalKeyboardKey.arrowUp, rows[0]),
      (LogicalKeyboardKey.arrowRight, button),
      (LogicalKeyboardKey.arrowDown, rows[1]),
    ]) {
      await t.sendKeyEvent(key);
      await t.pumpAndSettle();
      expect(to.hasPrimaryFocus, isTrue, reason: '$key');
    }
  });

  testWidgets('Esc goes back a page, closes only the dialog over one, and stays on the first', (t) async {
    await t.pumpWidget(MaterialApp(
      builder: (_, child) => ArrowsLeaveText(child: child!),
      home: Builder(
        builder: (c) => TextButton(
          autofocus: true,
          onPressed: () => Navigator.push(
              c,
              MaterialPageRoute<void>(
                  builder: (c) => TextButton(
                      autofocus: true,
                      onPressed: () => showDialog<void>(
                          context: c, builder: (_) => TextButton(autofocus: true, onPressed: () {}, child: const Text('dialog'))),
                      child: const Text('second')))),
          child: const Text('first'),
        ),
      ),
    ));
    Future<void> press(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.enter);
    expect(find.text('dialog'), findsOneWidget);
    await press(LogicalKeyboardKey.escape);
    expect(find.text('dialog'), findsNothing);
    expect(find.text('second'), findsOneWidget);
    await press(LogicalKeyboardKey.escape);
    expect(find.text('second'), findsNothing);
    await press(LogicalKeyboardKey.escape);
    expect(find.text('first'), findsOneWidget);
  });
}
