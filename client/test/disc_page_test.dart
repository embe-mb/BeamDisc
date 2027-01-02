import 'dart:async';

import 'package:beamdisc/api.dart';
import 'package:beamdisc/disc_structure.dart';
import 'package:beamdisc/screens/disc_page.dart';
import 'package:beamdisc/settings.dart';
import 'package:beamdisc/titles.dart';
import 'package:beamdisc/widgets/tech_badges.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A server that never answers, so the page stays as it is before its
/// disc structure arrives.
class _SilentApi extends BeamDiscApi {
  _SilentApi() : super(Uri.parse('http://127.0.0.1:1/'), null);

  @override
  Future<DiscMeta> meta(Disc d) => Completer<DiscMeta>().future;

  @override
  Future<DiscStructure?> structure(Disc d) => Completer<DiscStructure?>().future;
}

/// A server whose film information arrives later, while the page is open.
class _LateApi extends _SilentApi {
  final events = StreamController<Disc>.broadcast();
  @override
  Stream<Disc> get metaChanges => events.stream;
}

/// A server that has read the disc.
class _ReadApi extends _SilentApi {
  _ReadApi(this.s);
  final DiscStructure s;
  @override
  Future<DiscStructure?> structure(Disc d) async => s;
}

final _read = DiscStructure.fromJson({
  'kind': 'dvd', 'main_title': 1, 'disc': 'DVD-9', 'lines': '480i', 'hdr': '',
  'titles': [
    {
      'n': 1, 'seconds': 6000, 'class': 'main', 'aspect': '16:9', 'standard': 'NTSC', 'captions': true,
      'audio': [
        {'lang': 'en', 'codec': 'ac3', 'name': 'Dolby Digital', 'layout': '5.1'},
        {'lang': 'fr', 'codec': 'ac3', 'name': 'Dolby Digital', 'layout': '5.1'},
        {'lang': 'en', 'codec': 'ac3', 'name': 'Dolby Digital', 'layout': '2.0', 'surround': true},
        {'lang': 'en', 'codec': 'ac3', 'name': 'Dolby Digital', 'layout': '1.0', 'note': 'commentary'},
      ],
      'subs': [{'lang': 'en', 'codec': 'dvdsub'}],
    },
  ],
  'files': [{'name': 'a', 'size': 5000000000, 'role': ''}, {'name': 'b', 'size': 2000000000, 'role': ''}],
  'report': [
    ['General', [['Format', 'DVD Video (MPEG-PS)'], ['Overall bit rate', '6 000 kb/s']]],
    ['Video', [['Format', 'MPEG Video'], ['Maximum bit rate', '9 800 kb/s']]],
    ['Audio #1', [['Format', 'AC-3'], ['Commercial name', 'Dolby Digital'], ['Language', 'en']]],
    ['Text', [['Format', 'VobSub (picture)'], ['Language', 'en']]],
    'junk',
  ],
});

void main() {
  test('badges say what the disc holds, each kind of sound once', () {
    expect([for (final b in badgesFor(_read, _read.mainTitle)) '${b.big} ${b.small}'], [
      'DVD-9 DUAL LAYER', '480i NTSC', '16:9 WIDESCREEN', '5.1 DOLBY DIGITAL', '2.0 DOLBY SURROUND', 'CC CAPTIONS',
    ]);
    // An older server says none of it.
    expect(badgesFor(DiscStructure.fromJson({'kind': 'dvd', 'titles': []}), null), isEmpty);
  });

  for (final (name, size, scale) in [('a phone', const Size(360, 800), 1.6), ('a desktop', const Size(1600, 1000), 1.0)]) {
    testWidgets('the page shows badges and the technical report on $name', (tester) async {
      final disc = Disc(
        id: 'd3', title: 'Some Film', library: 1, path: 'Some Film', isFolder: true,
        kind: DiscKind.parse('dvd-video'), size: null, added: DateTime(2026), image: 'folder',
      );
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(MaterialApp(home: DiscPage(api: _ReadApi(_read), title: TitleGroup('k', [disc]))));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      // On its badge, and in the disc's details.
      expect(find.text('DVD-9'), findsNWidgets(2));
      expect(find.text('7.00 GB'), findsOneWidget);
      expect(find.text('Technical information'), findsOneWidget);
      expect(find.text('9 800 kb/s'), findsOneWidget);
      // The sound is folded until it's opened.
      expect(find.text('Commercial name'), findsNothing);
      unawaited(Scrollable.ensureVisible(tester.element(find.text('Audio #1')), alignment: 0.5));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Audio #1'));
      await tester.pumpAndSettle();
      expect(find.text('Commercial name'), findsOneWidget);
      expect(find.text('English'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the disc page shows film information that arrives while it is open', (tester) async {
    final disc = Disc(
      id: 'd2',
      title: 'Folder Name',
      library: 1,
      path: 'Folder Name/x.iso',
      isFolder: false,
      kind: DiscKind.parse('dvd-video'),
      size: 1,
      added: DateTime(2026),
      image: 'iso',
    );
    final api = _LateApi();
    await tester.pumpWidget(MaterialApp(home: DiscPage(api: api, title: TitleGroup('k', [disc]))));
    await tester.pump();
    expect(find.text('Folder Name'), findsWidgets);
    // The lookup saves to another copy of the same disc (the shelf's).
    final other = Disc(
      id: 'd2', title: 'Folder Name', library: 1, path: 'Folder Name/x.iso', isFolder: false,
      kind: DiscKind.parse('dvd-video'), size: 1, added: DateTime(2026), image: 'iso',
    )..meta = DiscMeta.fromJson({'title': 'The Real Title', 'year': 1995, 'source': 'tmdb'});
    api.events.add(other);
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('The Real Title'), findsWidgets);
    expect(find.text('1995'), findsOneWidget);
  });

  testWidgets('the disc page builds before its structure has loaded', (tester) async {
    final disc = Disc(
      id: 'd1',
      title: 'Some Film',
      library: 1,
      path: 'Some Film.iso',
      isFolder: false,
      kind: DiscKind.parse('dvd-video'),
      size: 1,
      added: DateTime(2026),
      image: 'iso',
    );
    await tester.pumpWidget(MaterialApp(home: DiscPage(api: _SilentApi(), title: TitleGroup('k', [disc]))));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Some Film'), findsWidgets);
  });

  testWidgets('a film on two discs lists both, each with its own play buttons', (tester) async {
    Disc part(int n) => Disc(
          id: 'p$n', title: 'Long Film', library: 0, path: 'Long Film (2001)/Disc $n.iso', isFolder: false,
          kind: DiscKind.parse('dvd-video'), size: 1, added: DateTime(2026), image: 'iso',
          set: DiscSet(key: 'k', name: 'Long Film (2001)', tv: false, disc: n, label: 'Disc $n'),
        );
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: DiscPage(api: _SilentApi(), title: TitleGroup('k', [part(2), part(1)]))));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Disc 1'), findsOneWidget);
    expect(find.text('Disc 2'), findsOneWidget);
    expect(find.text('Authentic Play'), findsNWidgets(2));
    expect(find.text('Fast Play'), findsNWidgets(2));
    expect(find.text('About Disc 1'), findsOneWidget);
  });

  testWidgets('a Video CD without menus has one Play button', (tester) async {
    final v = Disc.fromJson({
      'id': 'v', 'title': 'A Video CD', 'library': 0, 'path': 'A Video CD/x.cue', 'source': 'iso', 'kind': 'vcd',
      'size': 1, 'added': 0, 'image': 'i', 'set': null, 'meta': <String, dynamic>{},
    });
    DiscStructure made(String menu) => DiscStructure.fromJson({
      'kind': 'vcd', 'menu': false, 'top_menu': menu, 'main_title': 1, 'disc': 'VCD 2.0', 'lines': '240p',
      'titles': [{'n': 1, 'seconds': 2639, 'class': 'main', 'aspect': '4:3', 'standard': 'NTSC'}],
    });
    await tester.pumpWidget(MaterialApp(home: DiscPage(api: _ReadApi(made('')), title: groupTitles([v]).single, ui: UiMode.tv)));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('Authentic Play'), findsNothing);
    expect(find.text('Fast Play'), findsNothing);
    expect(find.text('BIN/CUE image'), findsOneWidget);
    expect(find.text('VIDEO CD'), findsOneWidget);
    // With them, both kinds, in every layout.
    for (final ui in [UiMode.desktop, UiMode.mobile, UiMode.tv]) {
      await tester.pumpWidget(MaterialApp(
          home: DiscPage(key: UniqueKey(), api: _ReadApi(made('pbc')), title: groupTitles([v]).single, ui: ui)));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Authentic Play'), findsOneWidget);
      expect(find.text('Fast Play'), findsOneWidget);
    }
  });
}
