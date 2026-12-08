import 'package:beamdisc/disc_structure.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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

  test('junk from the server is tolerated', () {
    final s = DiscStructure.fromJson({'kind': 'dvd', 'titles': [1, 'x', {'class': 'main'}, {}]});
    expect(s.titles.length, 2);
    expect(DiscStructure.fromJson({}).titles, isEmpty);
  });
}
