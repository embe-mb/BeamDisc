import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:beamdisc/api.dart';
import 'package:beamdisc/posters.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<Uint8List> png(int w, int h) async {
  final r = ui.PictureRecorder();
  Canvas(r).drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = const Color(0xFF3366CC));
  final i = await r.endRecording().toImage(w, h);
  return (await i.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

void main() {
  testWidgets('a picture is taken as it is, a huge one smaller, anything else refused', (t) async {
    await t.runAsync(() async {
      final small = await png(400, 600);
      expect(await preparePicture(small), same(small));
      final big = await preparePicture(await png(2400, 3600));
      final d = await ui.ImageDescriptor.encoded(await ui.ImmutableBuffer.fromUint8List(big));
      expect((d.width, d.height), (1000, 1500));
      for (final bad in [Uint8List(0), Uint8List.fromList('<html></html>'.codeUnits)]) {
        await expectLater(preparePicture(bad), throwsA(isA<PosterException>()));
      }
    });
  });

  test('only web addresses are fetched', () async {
    for (final bad in ['', 'file:///C:/x.png', 'ftp://a/b.png', 'https://']) {
      await expectLater(fetchPicture(bad), throwsA(isA<PosterException>()), reason: bad);
    }
  });

  test("a picture in the disc's folder comes before TMDB's, and after the user's choice", () {
    BeamDiscApi(Uri.parse('http://s:18080/'), 'tok');
    String shown(Map<String, dynamic> f) =>
        ((posterImage(DiscMeta(f), size: 'w342')! as ResizeImage).imageProvider as NetworkImage).url;
    const local = {'title': 'A', 'poster': '/x.jpg', 'local_cover': 'local-1.jpg'};
    expect(shown(local), endsWith('/art/local-1.jpg'));
    expect(shown({...local, 'cover': 'abc.png'}), endsWith('/art/abc.png'));
    expect(const DiscMeta(local).toForm().keys, ['title', 'poster']);
    expect([for (final p in Picture.values) p.localField], ['local_cover', 'local_show_poster', 'local_logo', 'local_disc_art']);
  });

  test("the user's poster comes first, and isn't sent back with the details", () {
    BeamDiscApi(Uri.parse('http://s:18080/'), 'tok');
    const m = DiscMeta({'title': 'A', 'poster': '/x.jpg', 'cover': 'abc.png'});
    expect(m.toForm().containsKey('cover'), isFalse);
    final i = (posterImage(m, size: 'w342')! as ResizeImage).imageProvider as NetworkImage;
    expect(i.url, 'http://s:18080/api/v1/art/abc.png');
    expect(i.headers, {'Authorization': 'Bearer tok'});
    final o = posterImage(const DiscMeta({'poster': '/x.jpg'}), size: 'w342')! as NetworkImage;
    expect(o.url, contains('tmdb.org'));
    expect(o.headers, isNull);
    expect(posterImage(const DiscMeta({'cover': 'abc.png'}), size: 'w342'), isNotNull);
    expect(posterImage(const DiscMeta(), size: 'w342'), isNull);
  });
}
