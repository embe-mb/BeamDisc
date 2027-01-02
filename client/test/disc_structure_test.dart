import 'package:beamdisc/disc_structure.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('what a Blu-ray says about itself, and nothing from an older server', () {
    final s = DiscStructure.fromJson({
      'kind': 'bluray', 'name': 'Some Film', 'set': [2, 3],
      'titles': [{'n': 800, 'seconds': 6000, 'class': 'main', 'pip': true, 'stereo': true}],
    });
    expect((s.name, s.set), ('Some Film', (2, 3)));
    expect((s.titles.first.pip, s.titles.first.stereo), (true, true));
    final old = DiscStructure.fromJson({'kind': 'bluray', 'set': null, 'titles': [{'n': 800, 'seconds': 6000, 'class': 'main'}]});
    expect((old.name, old.set, old.titles.first.pip), ('', null, false));
  });

  // A DVD, as the server reads it (abridged).
  final castAway = DiscStructure.fromJson({
    'kind': 'dvd',
    'titles': [
      {'n': 1, 'seconds': 8622.8, 'class': 'main'},
      {'n': 2, 'seconds': 27.5, 'class': 'clip'},
      {'n': 6, 'seconds': 77.8, 'class': 'extra'},
    ],
  });
  // A Blu-ray: an 8-hour menu loop and the film.
  final som = DiscStructure.fromJson({
    'kind': 'bluray',
    'titles': [
      {'n': 20, 'seconds': 30390.0, 'class': 'loop'},
      {'n': 30, 'seconds': 120.1, 'class': 'extra'},
      {'n': 700, 'seconds': 10480.0, 'class': 'main'},
    ],
  });

  test('DVD titles are matched by number', () {
    expect(castAway.classify(edition: 0, seconds: 8622), TitleClass.main);
    expect(castAway.classify(edition: 1, seconds: 27), TitleClass.clip);
    expect(castAway.classify(edition: 5, seconds: 77), TitleClass.extra);
    // Not in the table: by length.
    expect(castAway.classify(edition: 40, seconds: 30), TitleClass.clip);
  });

  test('Blu-ray playlists are matched by length', () {
    expect(som.classify(edition: 3, seconds: 10479.2), TitleClass.main);
    expect(som.classify(edition: -1, seconds: 30390), TitleClass.loop);
    expect(som.classify(edition: -1, seconds: 120), TitleClass.extra);
    expect(som.classify(edition: -1, seconds: 5000), TitleClass.main); // no match: 83 min by length
  });

  test('controls only for the programme', () {
    bool show(bool menu, bool seen, TitleClass? c) => isProgramme(menuActive: menu, menuSeen: seen, playing: c);
    expect(show(false, false, TitleClass.main), isTrue); // disc starts the film itself
    expect(show(false, false, TitleClass.extra), isFalse); // trailers before the menu
    expect(show(false, true, TitleClass.extra), isTrue); // a featurette picked from the menu
    expect(show(false, true, TitleClass.clip), isFalse); // a logo before the film
    expect(show(false, true, TitleClass.loop), isFalse);
    expect(show(true, true, TitleClass.main), isFalse); // a menu (or pop-up) is up
    expect(show(false, true, null), isFalse); // nothing playing yet
  });

  test('games and galleries are not the film', () {
    // A bonus disc: the longest title is a game.
    final bonus = DiscStructure.fromJson({
      'kind': 'dvd',
      'titles': [
        {'n': 1, 'seconds': 1446.4, 'class': 'interactive'},
        {'n': 2, 'seconds': 1279.9, 'class': 'main'},
        {'n': 3, 'seconds': 400.7, 'class': 'interactive'},
        {'n': 4, 'seconds': 203.6, 'class': 'extra'},
      ],
    });
    expect(bonus.mainTitle?.n, 2);
    expect(bonus.buttonTitles, '1,3');
    expect(bonus.classify(edition: 0, seconds: 1446), TitleClass.interactive);
    expect(isProgramme(menuActive: false, menuSeen: true, playing: TitleClass.interactive), isFalse);
    // Nothing but games and a short extra: the extra, not the longest game.
    final games = DiscStructure.fromJson({
      'kind': 'dvd',
      'titles': [
        {'n': 1, 'seconds': 1446.4, 'class': 'interactive'},
        {'n': 2, 'seconds': 203.6, 'class': 'extra'},
      ],
    });
    expect(games.mainTitle?.n, 2);
    expect(castAway.buttonTitles, isEmpty);
    expect(som.buttonTitles, isEmpty);
  });

  test('junk from the server is tolerated', () {
    final s = DiscStructure.fromJson({'kind': 'dvd', 'titles': [1, 'x', {'class': 'main'}, {}]});
    expect(s.titles.length, 2);
    expect(DiscStructure.fromJson({}).titles, isEmpty);
  });

  test('a DVD title keeps the picture shape its title set declares', () {
    final s = DiscStructure.fromJson({
      'kind': 'dvd',
      'titles': [
        {'n': 1, 'seconds': 7000.0, 'class': 'main', 'aspect': '4:3', 'letterbox': true},
        {'n': 2, 'seconds': 30.0, 'class': 'clip', 'aspect': '16:9'},
        {'n': 3, 'seconds': 30.0, 'class': 'clip', 'aspect': '2.35:1'},
        {'n': 4, 'seconds': 30.0, 'class': 'clip'},
      ],
    });
    expect(s.dvdTitle(0)?.aspect, '4:3');
    expect(s.dvdTitle(0)?.letterbox, isTrue);
    expect(s.dvdTitle(1)?.letterbox, isFalse);
    expect(zoomCrop(720, 480), '720x360+0+60');
    expect(zoomCrop(720, 576), '720x432+0+72');
    expect(s.dvdTitle(1)?.aspect, '16:9');
    expect(s.dvdTitle(2)?.aspect, isNull); // only the two DVD shapes
    expect(s.dvdTitle(3)?.aspect, isNull); // an older server
    expect(s.dvdTitle(-1), isNull); // a menu
  });

  test('chapter names come with the title, if the disc has any', () {
    final s = DiscStructure.fromJson({
      'kind': 'dvd',
      'titles': [
        {'n': 1, 'seconds': 7000.0, 'class': 'main', 'chapter_names': ['The Start', '', null]},
        {'n': 2, 'seconds': 30.0, 'class': 'clip'},
      ],
    });
    expect(s.dvdTitle(0)?.chapterNames, ['The Start', '', '']);
    expect(s.dvdTitle(1)?.chapterNames, isEmpty);
  });

  test("the film is the one the disc's own commands lead to", () {
    Map<String, dynamic> disc(Object? film) => {
          'kind': 'dvd',
          'main_title': film,
          'titles': [
            {'n': 1, 'seconds': 4564.0, 'class': 'main'},
            {'n': 4, 'seconds': 5595.0, 'class': 'main'},
          ],
        };
    expect(DiscStructure.fromJson(disc(1)).mainTitle?.n, 1);
    expect(DiscStructure.fromJson(disc(null)).mainTitle?.n, 4); // an older server: the longest
    expect(DiscStructure.fromJson(disc(9)).mainTitle?.n, 4); // no such title
  });

  test('a disc without a menu gives its extras controls at once', () {
    final s = DiscStructure.fromJson({'kind': 'dvd', 'menu': false, 'titles': []});
    expect(s.hasMenu, isFalse);
    expect(DiscStructure.fromJson({'kind': 'dvd', 'titles': []}).hasMenu, isTrue); // an older server
    expect(isProgramme(menuActive: false, menuSeen: false, playing: TitleClass.extra, hasMenu: false), isTrue);
    expect(isProgramme(menuActive: false, menuSeen: false, playing: TitleClass.clip, hasMenu: false), isFalse);
  });

  test('a disc with any Java menu or title says so', () {
    DiscStructure s(Map<String, dynamic> j) => DiscStructure.fromJson({'kind': 'bluray', 'titles': [], ...j});
    expect(s({'first_play': 'hdmv', 'top_menu': 'bdj', 'bd_titles': ['hdmv']}).javaMenus, isTrue);
    expect(s({'first_play': 'hdmv', 'top_menu': 'hdmv', 'bd_titles': ['hdmv', 'bdj']}).javaMenus, isTrue);
    expect(s({'first_play': 'hdmv', 'top_menu': 'hdmv', 'bd_titles': ['hdmv']}).javaMenus, isFalse);
    expect(s({}).javaMenus, isFalse);
  });

  test('a Video CD is one film with controls at once', () {
    final s = DiscStructure.fromJson({
      'kind': 'vcd', 'menu': false, 'top_menu': 'pbc', 'main_title': 1, 'disc': 'VCD 2.0',
      'titles': [{'n': 1, 'seconds': 45.0, 'class': 'main', 'aspect': '4:3'}],
    });
    expect(s.numberMenus, isTrue);
    expect(s.isBluray, isFalse);
    // The player calls it title 0, and however short it is, it's the film.
    expect(s.classify(edition: 0, seconds: 45), TitleClass.main);
    expect(s.dvdTitle(0)?.aspect, '4:3');
    expect(isProgramme(menuActive: false, menuSeen: false, playing: TitleClass.main, hasMenu: s.hasMenu), isTrue);
  });
}
