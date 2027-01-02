import 'dart:async';

import 'package:beamdisc/api.dart';
import 'package:beamdisc/disc_structure.dart';
import 'package:beamdisc/metadata/matcher.dart';
import 'package:beamdisc/posters.dart';
import 'package:beamdisc/screens/disc_page.dart';
import 'package:beamdisc/settings.dart';
import 'package:beamdisc/titles.dart';
import 'package:beamdisc/widgets/disc_case.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends BeamDiscApi {
  _Api() : super(Uri.parse('http://127.0.0.1:1/'), null);
  @override
  Future<DiscMeta> meta(Disc d) => Completer<DiscMeta>().future;
  @override
  Future<DiscStructure?> structure(Disc d) => Completer<DiscStructure?>().future;
}

Disc _disc(int? season, int? n, {Map<String, dynamic> meta = const {}}) => Disc(
      id: 's${season}d$n',
      title: 'x',
      library: 0,
      path: 'Show/$season/$n',
      isFolder: true,
      kind: DiscKind.dvdVideo,
      size: null,
      added: DateTime(2026),
      image: '/x',
      set: DiscSet(key: 'k', name: 'Some Show', tv: true, season: season, disc: n, label: n == null ? 'Season $season' : 'Disc $n'),
      meta: DiscMeta({'title': 'Some Show', 'media': 'tv', ...meta}),
    );

void main() {
  Future<void> show(WidgetTester t, List<Disc> discs, UiMode ui) => t.pumpWidget(MaterialApp(
      home: DiscPage(key: UniqueKey(), api: _Api(), title: groupTitles(discs).single, ui: ui)));

  testWidgets('a show opens to its seasons, and a season to its discs', (t) async {
    t.view.physicalSize = const Size(1400, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final ui in [UiMode.desktop, UiMode.tv, UiMode.mobile]) {
      await show(t, [_disc(2, 1), _disc(1, 1, meta: {'release': '1982-03-04'}), _disc(1, 2), _disc(0, 1)], ui);
      await t.pump();
      expect([for (final c in t.widgetList<DiscCase>(find.byType(DiscCase))) c.name], ['Season 1', 'Season 2', 'Specials']);
      expect(find.text('1982'), findsOneWidget);
      expect(find.text('Authentic Play'), findsNothing);
      await t.tap(find.byType(DiscCase).first);
      await t.pumpAndSettle();
      expect(find.byType(DiscCase), findsNothing);
      expect(find.text('Season 1'), findsOneWidget);
      expect(find.text('Authentic Play'), findsNWidgets(2));
      await t.tap(find.byTooltip('Back'));
      await t.pumpAndSettle();
      expect(find.byType(DiscCase), findsNWidgets(3));
    }
  });

  testWidgets('one season still has its card; its only disc plays from its page', (t) async {
    await show(t, [_disc(1, null, meta: {'resume': {'title': 1, 'pos': 300, 'dur': 3000}})], UiMode.desktop);
    await t.pump();
    expect(find.text('Resume Season 1, 5:00'), findsOneWidget);
    await t.ensureVisible(find.byType(DiscCase));
    await t.pumpAndSettle();
    await t.tap(find.byType(DiscCase));
    await t.pumpAndSettle();
    expect(find.text('Authentic Play'), findsOneWidget);
  });

  testWidgets('discs outside season folders are listed as before', (t) async {
    await show(t, [_disc(null, 1), _disc(null, 2)], UiMode.desktop);
    await t.pump();
    expect(find.byType(DiscCase), findsNothing);
    expect(find.text('Authentic Play'), findsNWidgets(2));
  });

  test("a show's poster and its seasons' are apart", () {
    String? url(TitleGroup g) => (titlePoster(g, size: 'w342') as NetworkImage?)?.url.split('/').last;
    final g = groupTitles([
      _disc(1, 1, meta: {'poster': '/one.jpg'}),
      _disc(2, 1, meta: {'poster': '/two.jpg', 'show_poster': '/show.jpg'}),
    ]).single;
    expect(url(g), 'show.jpg');
    expect(url(g.season(1)), 'one.jpg');
    expect(url(g.season(2)), 'two.jpg');
    // Until the show's is known, its first season's stands in.
    expect(url(groupTitles([_disc(1, 1, meta: {'poster': '/one.jpg'})]).single), 'one.jpg');
    // The user's own, wherever it is, comes first.
    expect(groupTitles([_disc(1, 1, meta: {'show_poster': '/a.jpg'}), _disc(2, 1, meta: {'own_show_poster': 'x.png'})])
        .single.showPosterDisc.set!.season, 2);
    // Shows already known are asked about once more; films aren't.
    expect(AutoMatcher.wantsArtwork(_disc(1, 1, meta: {'tmdb': 5, 'artwork': 2}), fanart: true), isTrue);
    expect(AutoMatcher.wantsArtwork(_disc(1, 1, meta: {'tmdb': 5, 'artwork': 3}), fanart: true), isFalse);
    // And neither picture the user chose is sent back as a detail.
    expect(const DiscMeta({'cover': 'a', 'own_show_poster': 'b', 'show_poster': '/c.jpg'}).toForm(), {'show_poster': '/c.jpg'});
  });
}
