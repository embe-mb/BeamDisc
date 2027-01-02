import 'package:beamdisc/api.dart';
import 'package:beamdisc/metadata/matcher.dart';
import 'package:beamdisc/metadata/regions.dart';
import 'package:beamdisc/metadata/title_guess.dart';
import 'package:beamdisc/metadata/tmdb.dart';
import 'package:beamdisc/settings.dart';
import 'package:beamdisc/titles.dart';
import 'package:beamdisc/ui_scale.dart';
import 'package:flutter_test/flutter_test.dart';

Disc disc(String path, Map<String, dynamic>? set, {String title = 'x'}) => Disc.fromJson({
      'id': path.hashCode.toRadixString(16),
      'title': title,
      'library': 0,
      'path': path,
      'source': 'iso',
      'kind': 'dvd-video',
      'size': 1,
      'added': 0,
      'image': '/i',
      'encrypted': false,
      'set': set,
      'meta': <String, dynamic>{},
    });

void main() {
  test('set fields and labels', () {
    final d = disc('Show/Season 2/Show S02 Disc 3.iso',
        {'key': 'k', 'name': 'Show', 'tv': true, 'season': 2, 'disc': 3, 'next': 'n'});
    expect(d.discLabel, 'Disc 3');
    expect(d.seasonLabel, 'Season 2');
    expect(d.set!.next, 'n');
    expect(d.displayTitle, 'Show'); // the set's name until matched
    final s0 = disc('Show/Specials/D1.iso', {'key': 'k', 'name': 'Show', 'tv': true, 'season': 0, 'disc': 1});
    expect(s0.seasonLabel, 'Specials');
    final single = disc('Film (1999).iso', null, title: 'Film (1999)');
    expect(single.discLabel, isNull);
    expect(single.displayTitle, 'Film'); // tidied up until matched
    expect(single.playingTitle, 'Film');
    expect(d.playingTitle, 'Show · Season 2 · Disc 3');
    final alone = disc('Film (1999)/FILM_D9.iso', {'key': 'k', 'name': 'Film', 'tv': false, 'label': 'FILM_D9'});
    expect(alone.playingTitle, 'Film'); // not its file's name
    final rip = disc('x.iso', null, title: 'The.Long.Summer.1965.COMPLETE.UHD.BLURAY-GROUP');
    expect(rip.playingTitle, 'The Long Summer');
    rip.meta = const DiscMeta({'title': 'The Long, Long Summer'});
    expect(rip.playingTitle, 'The Long, Long Summer');
  });

  test('discs of a set sort by season, then disc', () {
    final a = disc('a', {'key': 'k', 'name': 'S', 'tv': true, 'season': 2, 'disc': 1});
    final b = disc('b', {'key': 'k', 'name': 'S', 'tv': true, 'season': 1, 'disc': 2});
    final c = disc('c', {'key': 'k', 'name': 'S', 'tv': true, 'season': 1, 'disc': 1});
    expect(([a, b, c]..sort(compareInSet)).map((d) => d.path), ['c', 'b', 'a']);
  });

  test('a film on several discs and a show with seasons are one title each', () {
    final f1 = disc('Long Film (2001)/Disc 1.iso', {'key': 'f', 'name': 'Long Film (2001)', 'tv': false, 'disc': 1, 'label': 'Disc 1'});
    final f2 = disc('Long Film (2001)/Disc 2', {'key': 'f', 'name': 'Long Film (2001)', 'tv': false, 'disc': 2, 'label': 'Disc 2'});
    final one = disc('Alone (1999)', {'key': 'a', 'name': 'Alone (1999)', 'tv': false, 'label': ''});
    final s2 = disc('Show/Season 2', {'key': 's', 'name': 'Show', 'tv': true, 'season': 2, 'label': 'Season 2'});
    final s1b = disc('Show/Season 1/Disc 2.iso', {'key': 's', 'name': 'Show', 'tv': true, 'season': 1, 'disc': 2, 'label': 'Disc 2'});
    final s1a = disc('Show/Season 1/Disc 1.iso', {'key': 's', 'name': 'Show', 'tv': true, 'season': 1, 'disc': 1, 'label': 'Disc 1'});
    final sp = disc('Show/Specials/Disc 1.iso', {'key': 's', 'name': 'Show', 'tv': true, 'season': 0, 'disc': 1, 'label': 'Disc 1'});
    final titles = {for (final g in groupTitles([f2, s2, one, sp, f1, s1b, s1a])) g.key: g};
    expect(titles.length, 3);
    expect(titles['f']!.discs, [f1, f2]);
    expect(titles['f']!.countLabel, '2 DISCS');
    expect(titles['a']!.countLabel, isNull);
    expect(one.discLabel, isNull); // the film's folder is the disc
    final show = titles['s']!;
    expect(show.discs, [s1a, s1b, s2, sp]); // seasons, then specials
    expect(show.lead, s1a);
    expect(show.seasons, [1, 2, 0]);
    expect(show.countLabel, '2 SEASONS');
    expect(s2.discLabel, isNull); // the season's folder is the disc
    expect(s2.seasonLabel, 'Season 2');
    expect(show.watched, isFalse);
  });

  test('what a set is looked up by', () {
    final tv = disc('Some Show (2004)/Season 1/Disc 1', {'key': 'k', 'name': 'Some Show (2004)', 'tv': true, 'season': 1});
    expect(guessFor(tv), const TitleGuess('Some Show', 2004));
    final film = disc('Epic Saga (2001)/Epic Saga Disc 2.iso', {'key': 'k', 'name': 'Epic Saga (2001)', 'tv': false, 'disc': 2});
    expect(guessFor(film), const TitleGuess('Epic Saga', 2001));
    final one = disc('Some Film 1985/SOME_FILM.iso', null, title: 'Some Film 1985');
    expect(guessFor(one), const TitleGuess('Some Film', 1985));
  });

  test('disc and season numbers are not part of a title', () {
    expect(guessTitle('Epic Saga Disc 2.iso').title, 'Epic Saga');
    expect(guessTitle('EPIC_SAGA_D1.iso').title, 'EPIC SAGA');
    expect(guessTitle('Some.Show.S01D02.iso').title, 'Some Show');
    expect(guessTitle('D2 The Mighty Ducks (1994).iso'), const TitleGuess('D2 The Mighty Ducks', 1994));
  });

  test('TV details for a season', () {
    final show = <String, dynamic>{
      'name': 'Some Show',
      'original_name': 'Some Show',
      'first_air_date': '2004-09-22',
      'overview': 'The series.',
      'episode_run_time': [43],
      'vote_average': 8.1,
      'vote_count': 900,
      'genres': [
        {'name': 'Drama'}
      ],
      'created_by': [
        {'name': 'A. Writer'}
      ],
      'networks': [
        {'name': 'A Network'}
      ],
      'content_ratings': {
        'results': [
          {'iso_3166_1': 'US', 'rating': 'TV-14'}
        ]
      },
      'external_ids': {'imdb_id': 'tt0411008'},
      'poster_path': '/show.jpg',
      'backdrop_path': '/back.jpg',
    };
    final season = <String, dynamic>{'name': 'Season 2', 'overview': 'The second season.', 'air_date': '2005-09-21', 'poster_path': '/s2.jpg'};
    final m = Tmdb.tvDetailsFromJson(show, season, 4607, northAmerica);
    expect(m['title'], 'Some Show');
    expect(m['year'], '2004');
    expect(m['release'], '2005-09-21');
    expect(m['overview'], 'The second season.');
    expect(m['poster'], '/s2.jpg');
    expect(m['certification'], 'TV-14');
    expect(m['media'], 'tv');
    expect(m['season_name'], 'Season 2');
    expect(m['director'], 'A. Writer');
    expect(m['studio'], 'A Network');
    expect(m['imdb'], 'tt0411008');
    expect(m['runtime'], '43');
    // No season information: the series' own.
    final n = Tmdb.tvDetailsFromJson(show, null, 4607, northAmerica);
    expect(n['overview'], 'The series.');
    expect(n['poster'], '/show.jpg');
    expect(n.containsKey('season_name'), isFalse);
  });

  test('interface scale follows the display', () {
    expect(UiScale.scaleFor(UiMode.desktop, 1080, 0), 1.2);
    expect(UiScale.scaleFor(UiMode.desktop, 1440, 0), 1.6);
    // A small window keeps room for its layout.
    expect(UiScale.scaleFor(UiMode.desktop, 1440, 0, windowWidth: 1300), closeTo(1.048, 0.001));
    expect(UiScale.scaleFor(UiMode.desktop, 1440, 0, windowWidth: 900), 1.0);
    expect(UiScale.scaleFor(UiMode.desktop, 2160, 0), closeTo(2.4, 0.001));
    expect(UiScale.scaleFor(UiMode.desktop, 768, 0), 1.0); // never smaller on a desktop
    expect(UiScale.scaleFor(UiMode.tv, 720, 0), closeTo(0.667, 0.001));
    expect(UiScale.scaleFor(UiMode.mobile, 2160, 0), 1.0);
    expect(UiScale.scaleFor(UiMode.desktop, 1440, 150), 1.5); // fixed in Settings
  });
}
