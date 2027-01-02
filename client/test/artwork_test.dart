import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:beamdisc/api.dart';
import 'package:beamdisc/metadata/fanart.dart';
import 'package:beamdisc/metadata/matcher.dart';
import 'package:beamdisc/metadata/regions.dart';
import 'package:beamdisc/metadata/tmdb.dart';
import 'package:beamdisc/posters.dart';
import 'package:beamdisc/widgets/title_art.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> pic(String name, {String lang = 'en', String likes = '1', String? type, String disc = '1', String host = 'assets.fanart.tv'}) =>
    {'url': 'https://$host/fanart/movies/1/x/$name.png', 'lang': lang, 'likes': likes, if (type != null) 'disc_type': type, 'disc': disc};

Disc disc(DiscKind kind, {Map<String, dynamic> meta = const {}}) => Disc(
    id: 'a', title: 'A', library: 0, path: 'a', isFolder: false, kind: kind, size: 1, added: DateTime(2026), image: '/i',
    meta: DiscMeta(meta));

void main() {
  test('logos: the edition\'s language, then English, then none; no drawings', () {
    Map<String, dynamic> logo(String? lang, String file, double vote) =>
        {'iso_639_1': lang, 'file_path': file, 'vote_average': vote};
    String? pick(List<Map> logos, DiscRegion r) =>
        Tmdb.detailsFromJson({'title': 'A', 'images': {'logos': logos}}, 1, r)['logo'];
    final ja = regionFor('ja-JP');
    final all = [logo('en', '/en.png', 5), logo('en', '/en2.png', 6), logo('ja', '/ja.png', 1), logo(null, '/n.png', 9)];
    expect(pick(all, ja), '/ja.png');
    expect(pick(all, northAmerica), '/en2.png');
    expect(pick([logo('fr', '/fr.png', 9), logo(null, '/n.png', 1)], ja), '/n.png');
    expect(pick([logo('en', '/en.svg', 9)], ja), isNull);
  });

  test('disc art is of this very disc', () {
    final film = {
      'moviedisc': [
        pic('blu', type: 'bluray', likes: '9'),
        pic('dvd', type: 'dvd', likes: '2'),
        pic('dvd-liked', type: 'dvd', likes: '10'),
        pic('dvd2', type: 'dvd', disc: '2'),
        pic('elsewhere', type: 'dvd', likes: '99', host: 'example.org'),
      ],
    };
    expect(Fanart.disc(film, DiscKind.dvdVideo, null, 'en'), '/fanart/movies/1/x/dvd-liked.png');
    expect(Fanart.disc(film, DiscKind.dvdVideo, 2, 'en'), '/fanart/movies/1/x/dvd2.png');
    expect(Fanart.disc(film, DiscKind.dvdVideo, 3, 'en'), isNull);
    expect(Fanart.disc(film, DiscKind.uhd, 1, 'ja'), '/fanart/movies/1/x/blu.png');
    expect(Fanart.disc(film, DiscKind.vcd, 1, 'en'), isNull);
    expect(Fanart.disc({'moviedisc': 'junk'}, DiscKind.bluray, 1, 'en'), isNull);
    expect(Fanart.logo({'hdmovielogo': [pic('fr', lang: 'fr')], 'movielogo': [pic('old')]}, 'en'), '/fanart/movies/1/x/old.png');
  });

  test('known films are asked about once, and again once there is a fanart.tv key', () {
    Disc d(Map<String, dynamic> m) => disc(DiscKind.dvdVideo, meta: m);
    expect(AutoMatcher.wantsArtwork(d({}), fanart: true), isFalse);
    expect(AutoMatcher.wantsArtwork(d({'tmdb': 1}), fanart: false), isTrue);
    expect(AutoMatcher.wantsArtwork(d({'tmdb': 1, 'artwork': 1}), fanart: false), isFalse);
    expect(AutoMatcher.wantsArtwork(d({'tmdb': 1, 'artwork': 1}), fanart: true), isTrue);
    expect(AutoMatcher.wantsArtwork(d({'tmdb': 1, 'artwork': 2}), fanart: true), isFalse);
  });

  test("the user's own logo comes first, and isn't sent back with the details", () {
    BeamDiscApi(Uri.parse('http://s:18080/'), 'tok');
    const m = DiscMeta({'logo': '/l.png', 'fanart_logo': '/fanart/f.png', 'own_logo': 'abc.png', 'own_disc_art': 'd.png'});
    expect(m.toForm().keys, ['logo', 'fanart_logo']);
    expect(((logoImage(m)! as ResizeImage).imageProvider as NetworkImage).url, 'http://s:18080/api/v1/art/abc.png');
    expect((logoImage(const DiscMeta({'logo': '/l.png'}))! as NetworkImage).url, 'https://image.tmdb.org/t/p/w500/l.png');
    expect(logoImage(const DiscMeta()), isNull);
    expect(discArtImage(const DiscMeta({'logo': '/l.png'})), isNull);
  });

  test('a logo drawn in black is told from a coloured one', () {
    Uint8List dots(List<int> dot, int n) => Uint8List.fromList([for (var i = 0; i < n; i++) ...dot]);
    expect(darkLogo(dots([0, 0, 0, 255], 100)), isTrue);
    expect(darkLogo(dots([255, 255, 255, 255], 100)), isFalse);
    expect(darkLogo(dots([200, 0, 0, 255], 100)), isFalse); // dark red reads well enough
    expect(darkLogo(dots([0, 0, 0, 0], 100)), isFalse); // nothing there
    // White letters with a black outline.
    expect(darkLogo(Uint8List.fromList([...dots([0, 0, 0, 255], 80), ...dots([255, 255, 255, 255], 20)])), isFalse);
  });

  testWidgets('a logo already in memory shows as well as a new one', (t) async {
    final r = ui.PictureRecorder();
    Canvas(r).drawColor(const Color(0xFFFFFFFF), BlendMode.src);
    final data = (await t.runAsync(() async =>
        (await (await r.endRecording().toImage(40, 10)).toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List()))!;
    for (var visit = 1; visit <= 2; visit++) {
      await t.pumpWidget(Directionality(
          textDirection: TextDirection.ltr, child: FilmLogo(MemoryImage(data), label: 'A', key: ValueKey(visit))));
      for (var i = 0; i < 10; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
      expect(t.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity, 1, reason: 'visit $visit');
    }
  });

  testWidgets('the player shows the title until its logo is there, or if it can\'t be had', (t) async {
    final r = ui.PictureRecorder();
    Canvas(r).drawColor(const Color(0xFFFFFFFF), BlendMode.src);
    final data = (await t.runAsync(() async =>
        (await (await r.endRecording().toImage(40, 10)).toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List()))!;
    Future<void> show(Widget w) async {
      await t.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: Center(child: w)));
      for (var i = 0; i < 10; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
    }

    FilmLogo logo(Uint8List of) => FilmLogo(MemoryImage(of),
        key: UniqueKey(), label: 'A', fallback: const Text('A · Disc 2'), frame: (l) => Row(children: [l, const Text('Disc 2')]));
    await show(logo(data));
    expect(find.text('Disc 2'), findsOneWidget);
    expect(find.text('A · Disc 2'), findsNothing);
    await show(logo(Uint8List.fromList([1, 2, 3])));
    expect(find.text('A · Disc 2'), findsOneWidget);
    expect(find.text('Disc 2'), findsNothing);

    const style = TextStyle();
    await show(PlayingTitle(disc(DiscKind.dvdVideo, meta: {'title': 'Film'}),
        style: style, partStyle: style, logoSize: const Size(100, 40)));
    expect(find.text('Film'), findsOneWidget);
  });
}
