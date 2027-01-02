import 'dart:io';

import 'package:beamdisc/tracks.dart';
import 'package:beamdisc/widgets/language_flag.dart';
import 'package:beamdisc/widgets/subtitle_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('films the server converts have the same signs and flags', () {
    expect(SubtitleKind.ofCodec('pgs'), SubtitleKind.bluray);
    expect(SubtitleKind.ofCodec('text'), SubtitleKind.text);
    final a = buildTrackChoices(type: 'audio', mpvTracks: [{'type': 'audio', 'id': 1, 'lang': 'fra', 'codec': 'ac3'}]);
    expect(flagFor(a.single.lang), 'fr');
  });

  test('each subtitle track says what it is made of', () {
    Map<String, dynamic> t(int id, String codec) => {'type': 'sub', 'id': id, 'src-id': id, 'lang': 'en', 'codec': codec};
    final c = buildTrackChoices(type: 'sub', showClosedCaptions: true, mpvTracks: [
      t(1, 'hdmv_pgs_subtitle'),
      t(2, 'ass'),
      t(3, 'dvd_subtitle'),
      t(4, 'eia_608'),
      t(5, 'something_else'),
    ]);
    expect([for (final x in c) SubtitleKind.ofCodec(x.codec)],
        [SubtitleKind.bluray, SubtitleKind.text, SubtitleKind.dvd, null, SubtitleKind.captions]);
    final declared = buildTrackChoices(
        type: 'sub', mpvTracks: [t(3, 'dvd_subtitle')], declared: const [DiscTrack(lang: 'en', ids: [3])]);
    expect(SubtitleKind.ofCodec(declared.single.codec), SubtitleKind.dvd);
    expect(SubtitleKind.ofCodec(const TrackChoice('no', 'Off').codec), isNull);
  });

  testWidgets('the signs are all one size, and are read out', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: Column(children: [
          for (final k in SubtitleKind.values)
            for (final light in [false, true]) SubtitleBadge(k, onLight: light),
        ]),
      ),
    ));
    expect(tester.takeException(), isNull);
    for (final e in find.byType(SubtitleBadge).evaluate()) {
      expect(e.size, Size(SubtitleBadge.widthFor(20), 20));
    }
    expect(find.bySemanticsLabel('Text subtitles'), findsNWidgets(2));
  });

  test('every language has a flag, and every flag its picture', () {
    for (final code in ['en', 'eng', 'fra', 'fre', 'ja', 'cy', 'cat', 'chi', 'la']) {
      expect(File('assets/flags/${flagFor(code)}.png').existsSync(), isTrue, reason: code);
    }
    expect(flagFor(''), isNull);
    expect(flagFor('xx'), isNull);
    final c = buildTrackChoices(type: 'sub', mpvTracks: [
      {'type': 'sub', 'id': 1, 'src-id': 1, 'lang': 'fra', 'codec': 'ass'},
    ]);
    expect(flagFor(c.single.lang), 'fr');
  });
}
