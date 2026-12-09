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

  test('no year and several films with the exact title: only a far better known one is taken', () {
    const a = TmdbResult(id: 1, title: 'The Long Summer', year: 1965, popularity: 40, votes: 300);
    const b = TmdbResult(id: 2, title: 'The Long Summer', popularity: 1, votes: 2);
    expect(bestMatch(const TitleGuess('The Long Summer', null), [a, b])?.id, 1);
    expect(bestMatch(const TitleGuess('The Long Summer', 1965), [a, b])?.id, 1);
    expect(bestMatch(const TitleGuess('The Long Summer', null), [a])?.id, 1);
    // A remake about as well known: left for Identify, unless the disc's
    // file name gives the year.
    const c = TmdbResult(id: 3, title: 'The Long Summer', year: 2006, popularity: 25, votes: 150);
    expect(bestMatch(const TitleGuess('Long Summer', null), [a, c]), isNull);
    expect(bestMatch(const TitleGuess('Long Summer', null), [a, c], hintYear: 2006)?.id, 3);
  });

  test('close spellings match; a different number does not', () {
    const r = TmdbResult(id: 7, title: 'Robots vs Pirates: Reckoning', year: 2007, popularity: 9);
    expect(bestMatch(const TitleGuess('Robot vs Pirates - Reckonning', null), [r])?.id, 7);
    const ferry = TmdbResult(id: 8, title: 'Night Ferry Part III', year: 1990, popularity: 30);
    expect(bestMatch(const TitleGuess('Night Ferry - Part 3', null), [ferry])?.id, 8);
    const snap4 = TmdbResult(id: 9, title: 'Cold Snap IV', year: 2007, popularity: 20);
    expect(bestMatch(const TitleGuess('Cold Snap 2', null), [snap4]), isNull);
    // A looser title is fine when the file name's year agrees.
    const ex = TmdbResult(id: 10, title: 'Haunting: The Beginning', year: 2004, popularity: 8);
    expect(bestMatch(const TitleGuess('Haunting - Beginnings', null), [ex], hintYear: 2004)?.id, 10);
  });

  test('the wrong part of a series is not taken for a misspelt one', () {
    const heir = TmdbResult(id: 122, title: 'The Glass Crown: The Return of the Heir', year: 2003, votes: 25000);
    const rivers = TmdbResult(id: 121, title: 'The Glass Crown: The Two Rivers', year: 2002, votes: 22000);
    const g = TitleGuess('Glass Crown - The Twin Rivers', null);
    expect(bestMatch(g, [heir], hintYear: 2002), isNull);
    expect(bestMatch(g, [heir, rivers], hintYear: 2002)?.id, 121);
  });

  test('same title, one far better known (by votes)', () {
    const comet = TmdbResult(id: 348, title: 'Comet', year: 1979, votes: 15000, popularity: 10);
    const other = TmdbResult(id: 9, title: 'Comet', year: 2009, votes: 3, popularity: 9);
    expect(bestMatch(const TitleGuess('Comet', null), [other, comet])?.id, 348);
    const c3 = TmdbResult(id: 8077, title: 'Comet³', year: 1992, votes: 5000);
    expect(bestMatch(const TitleGuess('Comet 3', null), [c3])?.id, 8077);
  });

  test('an exact title wins over one that only contains it', () {
    const film = TmdbResult(id: 62, title: '2041: A Moon Voyage', year: 1968, votes: 12000);
    const doc = TmdbResult(id: 5, title: '2041: A Moon Voyage - A Look Behind the Stars', year: 1966, votes: 20);
    expect(bestMatch(const TitleGuess('2041 - A Moon Voyage', null), [doc, film], hintYear: 1966)?.id, 62);
    const rvp = TmdbResult(id: 395, title: 'RVP: Robots vs. Pirates', year: 2004, votes: 5000);
    const obscure = TmdbResult(id: 6, title: 'Robots vs Pirates', year: 2022, votes: 3);
    expect(bestMatch(const TitleGuess('Robots vs. Pirates', null), [obscure, rvp], hintYear: 2004)?.id, 395);
    const curse2 = TmdbResult(id: 794, title: 'Elsie: Curse II', year: 1978, votes: 900);
    expect(bestMatch(const TitleGuess('Curse 2', null), [curse2], hintYear: 1978)?.id, 794);
  });

  test('a year in the disc image file name', () {
    expect(yearInFileName('｢映画｣灯台の影  -THE_LIGHTHOUSE_SHADOW-  -1984(吹替版).ISO'), 1984);
    expect(yearInFileName('Night FerryⅠ(1985).iso'), 1985);
    expect(yearInFileName('｢映画｣2041年月の旅 -A Moon Voyage-  -1966(字幕版).ISO'), 1966);
    expect(yearInFileName('雪の王国 PART2_-2011年.ISO'), 2011);
    expect(yearInFileName('[DVDISO][映画]遠い灯台.iso'), isNull);
  });

  test('search variants', () {
    expect(searchVariants('Night Ferry - Part 3'),
        containsAll(['Night Ferry Part 3', 'Night Ferry Part III', 'Night Ferry']));
    expect(searchVariants('Ranger IV'), contains('Ranger 4'));
  });
}
