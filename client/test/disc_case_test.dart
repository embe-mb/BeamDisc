import 'package:beamdisc/api.dart';
import 'package:beamdisc/titles.dart';
import 'package:beamdisc/widgets/disc_case.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Disc _disc(String id, DiscKind kind, {bool encrypted = false}) => Disc(
      id: id, title: 'A Rather Long Film Title That Needs More Than Two Whole Lines', library: 1, path: '$id.iso',
      isFolder: false, kind: kind, size: 1, added: DateTime(2026), image: 'iso', encrypted: encrypted,
    )..meta = DiscMeta.fromJson({'year': 1999});

void main() {
  final both = TitleGroup('k', [
    _disc('a', DiscKind.bluray),
    _disc('b', DiscKind.dvdVideo, encrypted: true),
    _disc('c', DiscKind.dvdVideo),
  ]);

  test('a title lists each format once, with its own encryption', () {
    expect(both.formats, [(DiscKind.dvdVideo, true), (DiscKind.bluray, false)]);
  });

  test('a 4K Blu-ray is its own format, and plays as a Blu-ray', () {
    expect(DiscKind.parse('bluray', uhd: true), DiscKind.uhd);
    expect(DiscKind.parse('bluray'), DiscKind.bluray);
    expect(DiscKind.parse('dvd-video', uhd: true), DiscKind.dvdVideo);
    expect(DiscKind.uhd.isBluray && DiscKind.bluray.isBluray && !DiscKind.dvdVideo.isBluray, isTrue);
    final g = TitleGroup('k', [_disc('a', DiscKind.dvdVideo), _disc('b', DiscKind.bluray), _disc('c', DiscKind.uhd)]);
    expect(g.kind, DiscKind.uhd);
    expect(g.formats.map((f) => f.$1.plainName), ['DVD', 'Blu-ray', '4K UHD']);
  });

  // The narrowest case (three to a row on a small phone), at a normal and a
  // large text size: an overflow fails the test.
  for (final scale in [1.0, 1.6]) {
    Future<void> show(WidgetTester tester, bool caption) => tester.pumpWidget(MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Builder(
              builder: (context) => Center(
                child: SizedBox(
                  width: 100,
                  height: 150 + DiscCase.captionHeight(context),
                  child: DiscCase(title: both, caption: caption, onPlay: () {}),
                ),
              ),
            ),
          ),
        ));

    testWidgets('titles under the poster fit at text size $scale', (tester) async {
      await show(tester, true);
      expect(tester.takeException(), isNull);
      expect(find.text('DVD'), findsOneWidget);
      expect(find.text('Blu-ray'), findsOneWidget);
      expect(find.text('1999'), findsOneWidget);
      expect(find.byIcon(Icons.lock), findsOneWidget); // only the DVD
    });

    testWidgets('the banner names both formats at text size $scale', (tester) async {
      await show(tester, false);
      expect(tester.takeException(), isNull);
      expect(find.text('DVD + BLU-RAY · ENCRYPTED'), findsOneWidget);
      expect(find.byType(FormatTag), findsNothing);
    });
  }
}
