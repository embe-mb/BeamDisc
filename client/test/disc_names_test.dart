import 'dart:async';

import 'package:beamdisc/api.dart';
import 'package:beamdisc/disc_names.dart';
import 'package:beamdisc/metadata/disc_db.dart';
import 'package:beamdisc/tracks.dart';
import 'package:beamdisc/widgets/names_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> track(String lang, int pid, [String codec = 'ac3']) => {'lang': lang, 'codec': codec, 'pid': pid};

DiscStructure bluray({Map<String, dynamic>? names}) => DiscStructure.fromJson({
      'kind': 'bluray', 'main_title': 800, 'clips': [1000, 70000000000], 'names': names ?? {'own': {}, 'found': {}, 'looked_up': 0, 'listed': false},
      'titles': [
        {
          'n': 800, 'seconds': 6980.4, 'class': 'main', 'same_as': [801],
          'audio': [track('eng', 0x1100, 'truehd'), track('eng', 0x1101), track('eng', 0x1102), track('fra', 0x1103)],
          'subs': [track('eng', 0x12a0, 'pgs'), track('eng', firstTextSubtitle + 1, 'text')],
        },
        {'n': 12, 'seconds': 754.0, 'class': 'extra', 'audio': [track('eng', 0x1100)], 'subs': []},
      ],
    });

Map<String, dynamic> theirs(String type, String lang, String name, [String? says]) =>
    {'type': type, 'languageCode': lang, 'name': name, 'description': says};

const other = 'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF';

Map<String, dynamic> answer(String hash) => {
      'nodes': [
        {
          'releases': [
            {
              'discs': [
                {'contentHash': other, 'titles': [{'sourceFile': '00012.mpls', 'duration': '0:12:34', 'item': {'title': 'Wrong', 'type': 'Extra'}}]},
                {
                  'contentHash': hash,
                  'titles': [
                    {
                      'sourceFile': '00800.mpls', 'duration': '1:56:20', 'item': {'title': 'The film', 'type': 'MainMovie'},
                      'tracks': [
                        theirs('Video', 'eng', 'Mpeg4'),
                        theirs('Audio', 'eng', 'TrueHD'),
                        theirs('Audio', 'eng', 'Dolby Digital'), // inside the one before
                        theirs('Audio', 'eng', 'Dolby Digital', 'English'),
                        theirs('Audio', 'eng', 'Dolby Digital', 'Commentary by\nthe director'),
                        theirs('Audio', 'fra', 'Dolby Digital'),
                        theirs('Subtitles', 'eng', 'PGS', 'SDH'), theirs('Subtitles', 'eng', 'PGS'),
                        theirs('Subtitles', 'eng', 'PGS', 'Trivia'), theirs('Subtitles', 'eng', 'PGS'),
                      ],
                    },
                    {'sourceFile': '00012.mpls', 'duration': '0:12:34', 'item': {'title': 'The making of', 'type': 'Extra'}},
                    {'sourceFile': '00013.mpls', 'duration': '0:12:34', 'item': {'title': 'Not here', 'type': 'Extra'}},
                    'junk',
                  ],
                },
              ],
            },
          ],
        },
        null,
      ],
    };

class _Api extends BeamDiscApi {
  _Api() : super(Uri.parse('http://127.0.0.1:1/'), null);
  Map<String, String>? saved;
  @override
  Future<DiscNames> saveNames(Disc d, Map<String, String> names, {bool found = false, bool listed = false}) async {
    saved = names;
    return DiscNames(own: names);
  }
}

final _disc = Disc(
    id: 'a', title: 'A', library: 0, path: 'a', isFolder: true, kind: DiscKind.bluray, size: 1, added: DateTime(2026), image: '/i');

void main() {
  test('a disc goes by the sizes of its files', () {
    // MD5 of the two sizes, eight bytes each.
    expect(discDbHash(bluray()), matches(r'^[0-9A-F]{32}$'));
    expect(discDbHash(DiscStructure.fromJson({'kind': 'dvd', 'files': [{'name': 'x', 'size': 0}], 'titles': []})),
        '7DEA362B3FAC8E00956A4952A3D4F474'); // eight zero bytes
    expect(discDbHash(DiscStructure.fromJson({'kind': 'bluray', 'titles': []})), null); // an older server
  });

  test("only what's sure is taken from TheDiscDB", () {
    final s = bluray();
    final hash = discDbHash(s)!;
    expect(DiscDb.namesFrom(answer(hash), hash, s), {
      't12': 'The making of',
      'a800.${0x1102}': 'Commentary by the director',
      's800.${0x12a0}': 'SDH',
      's800.${firstTextSubtitle + 1}': 'Trivia',
    });
    expect(DiscDb.namesFrom(answer(other.replaceAll('F', 'E')), hash, s), null);
    for (final junk in [null, 'x', {}, {'nodes': 3}, {'nodes': [{'releases': [{'discs': [3]}]}]}]) {
      expect(DiscDb.namesFrom(junk, hash, s), null);
    }
    // Another length: not the same title. Other languages: not the same tracks.
    final odd = answer(hash);
    final titles = odd['nodes'][0]['releases'][0]['discs'][1]['titles'] as List;
    titles[1]['duration'] = '0:15:00';
    (titles[0]['tracks'] as List)[3] = theirs('Audio', 'deu', 'Dolby Digital', 'Wrong');
    expect(DiscDb.namesFrom(odd, hash, s)!.keys, ['s800.${0x12a0}', 's800.${firstTextSubtitle + 1}']);
  });

  test('a changed copy of a DVD goes by its titles', () {
    DiscStructure dvd(List<double> lengths) => DiscStructure.fromJson({
          'kind': 'dvd', 'main_title': 1, 'files': [{'name': 'x', 'size': 5}],
          'titles': [
            for (final (i, s) in lengths.indexed)
              {'n': i + 1, 'seconds': s, 'class': i == 0 ? 'main' : 'extra', 'chapters': i == 0 ? 3 : 1,
                if (i == 0) 'chapter_names': ['', 'From the disc', ''],
                'audio': [{'lang': 'en', 'codec': 'ac3', 'ids': [128]}, {'lang': 'en', 'codec': 'ac3', 'ids': [129]}],
                'subs': [{'lang': 'en', 'codec': 'dvdsub', 'ids': [32]}]},
          ],
        });
    Map<String, dynamic> listed({String format = 'DVD', String type = 'Movie', int leave = 0}) => {
          'nodes': [
            {'type': type, 'releases': [{'discs': [{'contentHash': other, 'format': format, 'titles': [
              for (final (n, d, name) in [('01', '1:58:42', 'The film'), ('03', '0:03:34', 'Opening'), ('04', '0:01:18', 'Breakfast'), ('05', '0:04:00', 'Song')].skip(leave))
                {'sourceFile': n, 'duration': d, 'item': {'title': name, 'type': n == '01' ? 'MainMovie' : 'Extra', 'chapters': [
                  if (n == '01') ...[{'index': 1, 'title': 'The start'}, {'index': 2, 'title': 'Theirs'}, {'index': 3, 'title': 'Chapter 3'}],
                  if (n == '03') ...[{'index': 1, 'title': 'One'}, {'index': 2, 'title': 'Too many'}],
                ]}, 'tracks': [
                  theirs('Audio', 'eng', 'Dolby Digital'), theirs('Audio', 'eng', 'Dolby Digital', 'Commentary'),
                  theirs('Subtitles', 'eng', 'Dvd Subtitles', 'For the deaf'), theirs('Subtitles', 'eng', 'Closed Captions', 'Captions'),
                ]},
            ]}]}]},
          ],
        };
    final s = dvd([7137.5, 0.5, 214.9, 79.1, 241.5]);
    final names = DiscDb.namesOfCopy(listed(), s)!;
    expect(names['t3'], 'Opening');
    expect(names['a1.129'], 'Commentary');
    expect(names['s1.32'], 'For the deaf');
    expect(names.keys.where(DiscNames.isChapter), ['c1.1', 'c1.2']);
    expect(chapterNames(DiscNames(found: names), s.titles[0]), ['The start', 'From the disc', '']);
    expect(chapterNames(DiscNames(found: names, own: const {'c1.2': 'Mine'}), s.titles[0]), ['The start', 'Mine', '']);
    expect(chapterNames(DiscNames(found: names), s.titles[1]), isEmpty);
    expect(DiscDb.namesOfCopy(listed(), dvd([7137.5, 0.5, 214.9, 79.1, 250])), null); // one is longer
    expect(DiscDb.namesOfCopy(listed(), dvd([7137.5, 0.5, 214.9])), null); // some are missing
    expect(DiscDb.namesOfCopy(listed(leave: 1), s), null); // too few to be sure
    expect(DiscDb.namesOfCopy(listed(format: 'Blu-ray'), s), null);
    expect(DiscDb.namesOfCopy(listed(type: 'Series'), s), null);
    expect(DiscDb.namesOfCopy(listed(type: 'Series'), s, series: true), isNotNull);
  });

  test('looked up once, and again after a month if it was missing', () {
    final now = DateTime(2026, 12, 30);
    expect(namesDue(null, now), false); // the server can't keep them
    expect(namesDue(const DiscNames(), now), true);
    expect(namesDue(DiscNames(lookedUp: now.subtract(const Duration(days: 3))), now), false);
    expect(namesDue(DiscNames(lookedUp: now.subtract(const Duration(days: 40))), now), true);
    expect(namesDue(DiscNames(listed: true, lookedUp: now.subtract(const Duration(days: 400))), now), false);
  });

  test("the player's lists use the names, the user's first", () {
    final s = bluray(names: {
      'own': {'a800.4353': 'With the cast'},
      'found': {'a800.4353': 'Commentary', 'a800.4354': 'English narration', 's800.${firstTextSubtitle + 1}': 'Trivia'},
    });
    List<String> of(String type, {int playlist = 800}) => [
          for (final c in buildTrackChoices(type: type, nameOf: trackNames(s.names, s.titleOf(playlist), playlist: playlist), mpvTracks: [
            for (final t in type == 'audio' ? s.titles[0].audio : s.titles[0].subs)
              {'type': type, 'id': t.pid, 'src-id': t.pid, 'lang': t.lang, 'codec': t.codec}
          ]))
            c.label
        ];
    expect(of('audio'), ['English', 'English (With the cast)', 'English narration', 'French']);
    expect(of('sub'), ['English', 'English (Trivia)']);
    // A copy of the film can list its text subtitles in another order.
    expect(of('audio', playlist: 801)[1], 'English (With the cast)');
    expect(of('sub', playlist: 801), ['English 1', 'English 2']);
  });

  testWidgets('names are given in the dialog', (t) async {
    final api = _Api();
    final s = bluray(names: {'own': {'a800.4352': 'Old'}, 'found': {'t12': 'The making of'}});
    await t.pumpWidget(MaterialApp(home: Scaffold(body: NamesDialog(api: api, disc: _disc, structure: s,
        lookUp: (_, __, ___) async => throw DiscDbException("Couldn't reach TheDiscDB.")))));
    expect(find.text('The making of'), findsWidgets);
    await t.enterText(find.byType(TextField).at(0), '');
    await t.enterText(find.byType(TextField).at(1), " Director's commentary ");
    await t.tap(find.text('Look up on TheDiscDB'));
    await t.pumpAndSettle();
    expect(find.text("Couldn't reach TheDiscDB."), findsOneWidget);
    // Enter in a box goes to Save.
    await t.showKeyboard(find.byType(TextField).at(1));
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(api.saved, {'a800.4353': "Director's commentary"});
    expect(t.takeException(), isNull);
  });
}
