import 'package:beamdisc/api.dart';
import 'package:beamdisc/settings.dart';
import 'package:beamdisc/widgets/disc_document.dart';
import 'package:beamdisc/widgets/disc_files.dart';
import 'package:beamdisc/widgets/disc_viewer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _files = [
  DiscExtra(ExtraKind.image, 'WALL_1024.JPG', 'http://127.0.0.1:1/0', folder: 'COMMON/IMAGES/EN', size: 200000),
  DiscExtra(ExtraKind.document, 'MAZE.PDF', 'http://127.0.0.1:1/1', folder: 'PRINT', size: 2 << 20),
  DiscExtra(ExtraKind.document, 'HOW_TO.PDF', 'http://127.0.0.1:1/2', size: 1000),
  DiscExtra(ExtraKind.video, 'CLIP.MOV', 'http://127.0.0.1:1/3', folder: 'FR/MOVIES', size: 300000),
];

void main() {
  test('what there is, and what each is called', () {
    expect(filesSummary(_files), '1 picture · 2 documents · 1 clip');
    expect(filesSummary(const []), '');
    expect([for (final f in _files) fileLabel(f)], ['WALL 1024 (EN)', 'MAZE', 'HOW TO', 'CLIP (FR)']);
  });

  for (final ui in [UiMode.desktop, UiMode.mobile, UiMode.tv]) {
    final canSave = ui != UiMode.tv;
    testWidgets('the DVD-ROM page on ${ui.name}', (t) async {
      await t.pumpWidget(MaterialApp(
          home: DiscFilesPage(api: BeamDiscApi(Uri.parse('http://127.0.0.1:1/'), null), title: 'A', files: _files, ui: ui)));
      await t.pump();
      expect(find.text('WALL 1024 (EN)'), findsOneWidget);
      expect(find.text('CLIP (FR)'), findsOneWidget);
      expect(find.text('MAZE'), findsOneWidget);
      expect(find.text('Documents to save and print'), ui == UiMode.desktop ? findsOneWidget : findsNothing);
      expect(find.text('2.0 MB'), findsOneWidget);
      // A remote starts on the first picture and opens it.
      await t.tap(find.text('WALL 1024 (EN)'));
      await t.pump(const Duration(milliseconds: 400));
      expect(find.byTooltip('Close'), findsOneWidget);
      expect(find.byTooltip('Save'), canSave ? findsOneWidget : findsNothing);
      await t.tap(find.byTooltip('Close'));
      await t.pumpAndSettle();
      expect(find.byTooltip('Close'), findsNothing);
    });
  }

  testWidgets('a remote goes through the pictures, to the buttons and back', (t) async {
    final saved = <int>[];
    await t.pumpWidget(MaterialApp(
        home: Builder(
            builder: (c) => TextButton(
                onPressed: () => showViewer(c,
                    count: 3, at: 1, name: (i) => 'name $i', show: (_, i) => Text('picture $i'), save: (_, i) => saved.add(i)),
                child: const Text('open')))));
    Future<void> press(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.pumpAndSettle();
    }

    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text('2 of 3'), findsOneWidget);
    for (final (k, n) in [
      (LogicalKeyboardKey.arrowRight, 2),
      (LogicalKeyboardKey.arrowRight, 2),
      (LogicalKeyboardKey.arrowLeft, 1),
      (LogicalKeyboardKey.arrowLeft, 0),
      (LogicalKeyboardKey.arrowLeft, 0),
    ]) {
      await press(k);
      expect(find.text('picture $n'), findsOneWidget);
      expect(find.text('name $n'), findsOneWidget);
    }
    await press(LogicalKeyboardKey.arrowUp);
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.enter);
    expect(saved, [0]);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowRight);
    expect(find.text('picture 1'), findsOneWidget);
    await press(LogicalKeyboardKey.escape);
    expect(find.text('picture 1'), findsNothing);
  });

  testWidgets('a remote turns pages, zooms and moves around', (t) async {
    var page = 1;
    await t.pumpWidget(MaterialApp(
        home: PagedDocument(
            pages: List.filled(3, const Size(612, 792)),
            onPage: (n) => page = n,
            builder: (n) => ColoredBox(color: Colors.white, child: Text('page $n')))));
    Future<void> press(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.pumpAndSettle();
    }

    Rect shown() => t.getRect(find.ancestor(of: find.text('page $page'), matching: find.byType(ColoredBox)).first);
    await press(LogicalKeyboardKey.arrowLeft);
    expect(page, 1);
    await press(LogicalKeyboardKey.arrowRight);
    expect(page, 2);
    await press(LogicalKeyboardKey.arrowDown);
    expect(page, 3);
    await press(LogicalKeyboardKey.arrowDown);
    expect(page, 3);
    await press(LogicalKeyboardKey.arrowUp);
    expect(page, 2);
    final whole = shown();
    await press(LogicalKeyboardKey.select);
    expect(shown().height, closeTo(whole.height * 1.75, 1));
    expect(shown().top, closeTo(0, 1));
    // Down the page first, then on to the next one's top.
    final top = shown().top;
    await press(LogicalKeyboardKey.arrowDown);
    expect(page, 2);
    expect(shown().top, lessThan(top));
    for (var i = 0; i < 8 && page == 2; i++) {
      await press(LogicalKeyboardKey.arrowDown);
    }
    expect(page, 3);
    expect(shown().top, closeTo(0, 1));
    // Held down, an arrow doesn't run on into other pages.
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
    expect(page, 2);
    for (var i = 0; i < 20; i++) {
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
      await t.pump(const Duration(milliseconds: 150));
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
    expect(page, 2);
    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.enter);
    expect(shown(), whole);
  });
}
