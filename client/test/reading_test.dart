import 'dart:async';

import 'package:beamdisc/api.dart';
import 'package:beamdisc/disc_structure.dart';
import 'package:beamdisc/input/arrow_focus.dart';
import 'package:beamdisc/input/gamepad.dart';
import 'package:beamdisc/screens/disc_page.dart';
import 'package:beamdisc/settings.dart';
import 'package:beamdisc/titles.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends BeamDiscApi {
  _Api(this.s) : super(Uri.parse('http://127.0.0.1:1/'), null);
  final DiscStructure s;
  @override
  Future<DiscMeta> meta(Disc d) => Completer<DiscMeta>().future;
  @override
  Future<DiscStructure?> structure(Disc d) async => s;
}

Future<void> press(WidgetTester t, LogicalKeyboardKey l, PhysicalKeyboardKey p) async {
  dispatchKeyToFocus(KeyDownEvent(physicalKey: p, logicalKey: l, timeStamp: Duration.zero));
  dispatchKeyToFocus(KeyUpEvent(physicalKey: p, logicalKey: l, timeStamp: Duration.zero));
  await t.pumpAndSettle(const Duration(milliseconds: 100));
}

Future<void> down(WidgetTester t) => press(t, LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown);
Future<void> up(WidgetTester t) => press(t, LogicalKeyboardKey.arrowUp, PhysicalKeyboardKey.arrowUp);

Widget app(Widget home) => MaterialApp(
    builder: (_, child) => ArrowsLeaveText(child: CenteredFocus(child: child!)), home: home);

void main() {
  // An Android TV's 1080p screen is 960x540 to an app; TV mode draws it at half size.
  testWidgets('a film on several discs opens on a TV with its Play button in view', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final s = DiscStructure.fromJson({'kind': 'dvd', 'main_title': 1, 'titles': [{'n': 1, 'seconds': 6000, 'class': 'main'}]});
    Disc disc(int n) => Disc.fromJson({
          'id': '$n', 'title': 'Some Film', 'library': 0, 'path': 'Some Film/Disc $n', 'source': 'folder',
          'kind': 'dvd-video', 'size': 1, 'added': 0, 'image': 'folder',
          'set': {'key': 'k', 'name': 'Some Film', 'disc': n},
          'meta': {'source': 'tmdb', 'overview': 'Words about it. ' * 90, 'cast': 'Somebody, ' * 30},
        });
    await t.pumpWidget(app(DiscPage(api: _Api(s), title: groupTitles([disc(1), disc(2)]).single, ui: UiMode.tv)));
    await t.pumpAndSettle();
    final play = find.text('Authentic Play').first;
    expect(t.getRect(play).bottom, lessThan(1080));
    expect(Focus.of(t.element(play)).hasFocus, isTrue);
  });

  for (final ui in [UiMode.tv, UiMode.desktop]) {
    testWidgets('the arrows show all of a disc\'s page, opened parts too (${ui.name})', (t) async {
      t.view.physicalSize = const Size(1280, 720);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final s = DiscStructure.fromJson({
        'kind': 'bluray', 'main_title': 800,
        'titles': [{'n': 800, 'seconds': 6000, 'class': 'main'}],
        'report': [
          ['General', [for (var i = 0; i < 12; i++) ['General $i', 'x']]],
          ['Video', [for (var i = 0; i < 25; i++) ['Video $i', 'x']]],
          ['Audio #1', [['Format', 'AC-3']]],
          for (var i = 1; i <= 30; i++) ['Text #$i', [['Format', 'PGS'], ['Language', 'en']]],
        ],
      });
      final disc = Disc(
          id: 'd', title: 'Some Film', library: 1, path: 'Some Film', isFolder: true,
          kind: DiscKind.parse('bluray'), size: null, added: DateTime(2026), image: 'folder');
      await t.pumpWidget(app(DiscPage(api: _Api(s), title: TitleGroup('d', [disc]), ui: ui)));
      await t.pumpAndSettle();

      final seen = <String>{};
      void look() {
        for (final e in find.byType(SelectableText).evaluate()) {
          final r = t.getRect(find.byWidget(e.widget));
          if (r.top >= 0 && r.bottom <= 720) seen.add('${(r.top + pos(t).pixels).round()}');
        }
      }

      Future<int> to(Future<void> Function(WidgetTester) go, bool Function() there) async {
        for (var i = 0; i < 60; i++) {
          if (there()) return i;
          await go(t);
          look();
        }
        fail('never got there');
      }

      look();
      // Down to the video, across to the second column, and down to its last
      // part, closed so far.
      final subs = find.text('Subtitles');
      bool on(String part) {
        final at = FocusManager.instance.primaryFocus?.context;
        return at != null && find.descendant(of: find.byWidget(at.widget), matching: find.text(part)).evaluate().isNotEmpty &&
            at.findAncestorWidgetOfExactType<ExpansionTile>() != null;
      }

      await to(down, () => on('Video'));
      await press(t, LogicalKeyboardKey.arrowRight, PhysicalKeyboardKey.arrowRight);
      look();
      expect(on('Audio #1') || on('Subtitles'), isTrue);
      await to(down, () => on('Subtitles'));
      final from = t.getTopLeft(subs).dy;
      await press(t, LogicalKeyboardKey.enter, PhysicalKeyboardKey.enter);
      await t.pumpAndSettle(const Duration(milliseconds: 300));
      await t.pumpAndSettle();
      // What it holds comes up by itself, its heading still there.
      expect(t.getTopLeft(subs).dy, inInclusiveRange(0, from));
      expect(t.getRect(find.text('Text #8')).bottom, lessThan(720));
      look();
      // The rest is read with Down, to the very end, and back again.
      await to(down, () => pos(t).extentAfter < 1);
      expect(t.getRect(find.text('Text #30')).bottom, lessThan(720));
      final missed = [
        for (final e in find.byType(SelectableText).evaluate())
          if (!seen.contains('${(t.getRect(find.byWidget(e.widget)).top + pos(t).pixels).round()}'))
            '${(e.widget as SelectableText).data} at ${t.getRect(find.byWidget(e.widget)).top + pos(t).pixels}',
      ];
      expect(missed, isEmpty, reason: 'never in view');
      await to(up, () => pos(t).pixels < 1);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 20));
    });
  }

  testWidgets('a page of nothing but text is read from its stops', (t) async {
    t.view.physicalSize = const Size(800, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(app(Scaffold(
      body: ListView(children: [
        for (var i = 0; i < 12; i++) ReadStop(child: SizedBox(height: i.isEven ? 90 : 900, child: Text('Part $i'))),
      ]),
    )));
    await t.pumpAndSettle();
    for (var i = 0; i < 40 && pos(t).extentAfter >= 1; i++) {
      final was = pos(t).pixels;
      await down(t);
      expect(pos(t).pixels - was, lessThan(600)); // never past something unseen
    }
    expect(pos(t).extentAfter, lessThan(1));
    for (var i = 0; i < 40 && pos(t).pixels >= 1; i++) {
      await up(t);
    }
    expect(pos(t).pixels, lessThan(1));
  });
}

ScrollPosition pos(WidgetTester t) => t.state<ScrollableState>(find.byType(Scrollable).first).position;
