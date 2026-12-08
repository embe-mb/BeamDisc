import 'package:beamdisc/metadata/matcher.dart';
import 'package:beamdisc/metadata/regions.dart';
import 'package:beamdisc/metadata/title_guess.dart';
import 'package:beamdisc/metadata/tmdb.dart';
import 'package:flutter_test/flutter_test.dart';

/// A trimmed TMDB answer for one film, as asked for in Japanese.
Map<String, dynamic> _film({String overview = 'ja overview', String tagline = ''}) => {
      'title': '千と千尋の神隠し',
      'original_title': '千と千尋の神隠し',
      'release_date': '2001-07-20',
      'runtime': 125,
      'overview': overview,
      'tagline': tagline,
      'poster_path': '/default.jpg',
      'backdrop_path': '/back.jpg',
      'images': {
        'posters': [
          {'iso_639_1': 'en', 'file_path': '/en.jpg', 'vote_average': 9.0},
          {'iso_639_1': 'ja', 'file_path': '/ja-low.jpg', 'vote_average': 4.0},
          {'iso_639_1': 'ja', 'file_path': '/ja-best.jpg', 'vote_average': 6.5},
          {'iso_639_1': null, 'file_path': '/none.jpg', 'vote_average': 8.0},
        ],
      },
      'release_dates': {
        'results': [
          {
            'iso_3166_1': 'US',
            'release_dates': [
              {'type': 3, 'release_date': '2002-09-20T00:00:00.000Z', 'certification': 'PG'},
            ],
          },
          {
            'iso_3166_1': 'JP',
            'release_dates': [
              {'type': 5, 'release_date': '2002-07-19T00:00:00.000Z', 'certification': ''},
              {'type': 3, 'release_date': '2001-07-20T00:00:00.000Z', 'certification': 'G'},
            ],
          },
        ],
      },
      'translations': {
        'translations': [
          {'iso_639_1': 'en', 'iso_3166_1': 'US', 'data': {'overview': 'en overview', 'tagline': 'en tagline'}},
        ],
      },
    };

void main() {
  test('a Japanese edition gets Japanese text, poster, date and rating', () {
    final m = Tmdb.detailsFromJson(_film(), 129, regionFor('ja-JP'));
    expect(m['title'], '千と千尋の神隠し');
    expect(m['overview'], 'ja overview');
    expect(m['poster'], '/ja-best.jpg');
    expect(m['release'], '2001-07-20');
    expect(m['year'], '2001');
    expect(m['certification'], 'G');
    expect(m['region'], 'ja-JP');
  });

  test('text missing in that language comes from North America', () {
    final m = Tmdb.detailsFromJson(_film(overview: ''), 129, regionFor('ja-JP'));
    expect(m['overview'], 'en overview');
    expect(m['tagline'], 'en tagline');
  });

  test('a country without a rating gets none, not another country\'s', () {
    final m = Tmdb.detailsFromJson(_film(), 129, regionFor('de-DE'));
    expect(m.containsKey('certification'), isFalse);
    expect(m['release'], '2001-07-20'); // the film's own date when the country has none
    expect(m['poster'], '/default.jpg'); // no German poster
    expect(m['region'], 'de-DE');
  });

  test('North America is the default', () {
    final m = Tmdb.detailsFromJson(_film(), 129, northAmerica);
    expect(m['certification'], 'PG');
    expect(m['release'], '2002-09-20');
    expect(m['region'], 'en-US');
    expect(regionFor(null).code, 'en-US');
    expect(regionFor('xx-XX').code, 'en-US');
  });

  test('every region code is one the server accepts', () {
    final ok = RegExp(r'^[a-z]{2}-[A-Z]{2}$');
    for (final r in discRegions) {
      expect(ok.hasMatch(r.code), isTrue, reason: r.code);
    }
    expect(discRegions.map((r) => r.code).toSet().length, discRegions.length);
  });

  test('no year and several films with the exact title: not guessed', () {
    const a = TmdbResult(id: 1, title: 'The Long Summer', year: 1965, popularity: 40);
    const b = TmdbResult(id: 2, title: 'The Long Summer', popularity: 1);
    expect(bestMatch(const TitleGuess('The Long Summer', null), [a, b]), isNull);
    expect(bestMatch(const TitleGuess('The Long Summer', 1965), [a, b])?.id, 1);
    expect(bestMatch(const TitleGuess('The Long Summer', null), [a])?.id, 1);
  });
}
