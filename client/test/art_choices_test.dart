import 'package:beamdisc/api.dart';
import 'package:beamdisc/metadata/art_choices.dart';
import 'package:beamdisc/metadata/fanart.dart';
import 'package:beamdisc/metadata/tmdb.dart';
import 'package:beamdisc/widgets/poster_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Disc disc(DiscKind kind, {DiscSet? set, Map<String, dynamic> meta = const {}}) => Disc(
    id: 'a', title: 'A', library: 0, path: 'a', isFolder: false, kind: kind, size: 1, added: DateTime(2026), image: '/i',
    set: set, meta: DiscMeta(meta));

Map<String, dynamic> pic(String name, {String lang = 'en', String likes = '1', Map<String, String> more = const {}}) =>
    {'url': 'https://assets.fanart.tv/fanart/$name.png', 'lang': lang, 'likes': likes, ...more};

void main() {
  test("a season's own posters come before the series', in the edition's language first", () {
    const s2 = DiscSet(key: 'k', name: 'A', tv: true, season: 2, disc: 1);
    final fanart = Fanart.choices({
      'seasonposter': [pic('s1', more: {'season': '1'}), pic('s2', more: {'season': '2'})],
      'tvposter': [pic('show')],
    }, Picture.poster, disc: disc(DiscKind.dvdVideo, set: s2));
    expect([for (final c in fanart) c.label], ['EN · fanart.tv', 'Series · EN · fanart.tv']);
    expect(fanart.first.full, 'https://assets.fanart.tv/fanart/s2.png');
    expect(fanart.first.thumb, 'https://assets.fanart.tv/preview/s2.png');

    final tmdb = Tmdb.choicesFromJson({
      'posters': [
        {'file_path': '/fr.jpg', 'iso_639_1': 'fr', 'vote_average': 9},
        {'file_path': '/en.jpg', 'iso_639_1': 'en', 'vote_average': 1},
        {'file_path': '/en2.jpg', 'iso_639_1': 'en', 'vote_average': 5.5},
        {'file_path': '/ja.jpg', 'iso_639_1': 'ja', 'vote_average': 0},
        {'file_path': '/none.jpg', 'iso_639_1': null, 'vote_average': 3},
        {'file_path': 'https://example.org/x.jpg', 'iso_639_1': 'en', 'vote_average': 10},
        'junk',
      ],
    }, Picture.poster);
    final sorted = sortedChoices([...fanart, ...tmdb, ...tmdb], 'ja');
    expect([for (final c in sorted) c.full.split('/').last],
        ['ja.jpg', 's2.png', 'en2.jpg', 'en.jpg', 'none.jpg', 'fr.jpg', 'show.png']);
  });

  test("this very disc's pictures come first; the others are still offered", () {
    Map<String, dynamic> d(String n, String type, String disc) => pic(n, more: {'disc_type': type, 'disc': disc});
    final all = Fanart.choices({
      'moviedisc': [d('b1', 'bluray', '1'), d('d1', 'dvd', '1'), d('d2', 'dvd', '2')],
    }, Picture.discArt,
        disc: disc(DiscKind.dvdVideo, set: const DiscSet(key: 'k', name: 'A', tv: false, disc: 2)));
    expect([for (final c in sortedChoices(all, 'en')) c.note], ['DVD · Disc 2', 'DVD', 'Blu-ray']);
  });

  for (final size in const [Size(1280, 720), Size(400, 860), Size(860, 390)]) {
    testWidgets('the pictures fit a ${size.width.round()} wide window', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
          home: PosterDialog(
              api: BeamDiscApi(Uri.parse('http://127.0.0.1:1/'), null),
              discs: [disc(DiscKind.dvdVideo)],
              choices: (_, __) async => (
                    [for (var i = 0; i < 40; i++) ArtChoice(thumb: 'http://127.0.0.1:1/$i', full: '$i', source: 'TMDB', language: 'en')],
                    ['fanart.tv took too long to answer'],
                  ))));
      await t.pump();
      expect(find.text('40 pictures to choose from'), findsOneWidget);
      expect(find.text('fanart.tv took too long to answer'), findsOneWidget);
      expect(find.text('EN · TMDB'), findsWidgets);
      expect(find.text('Or use your own'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
