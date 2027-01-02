/// Every poster, logo or disc picture TMDB and fanart.tv have for a title,
/// for the user to choose from.
library;

import '../api.dart';
import 'fanart.dart';
import 'matcher.dart';
import 'regions.dart';
import 'tmdb.dart';

class ArtChoice {
  const ArtChoice({required this.thumb, required this.full, required this.source, this.language, this.note, this.rank = 0});

  /// A small copy to choose by, and the one to keep.
  final String thumb;
  final String full;

  /// "TMDB" or "fanart.tv".
  final String source;

  /// Two letters, or null for a picture without words.
  final String? language;

  /// What it's of, when that isn't plain: "DVD · Disc 2", "Series".
  final String? note;

  /// Lower comes first, before language and votes.
  final int rank;

  String get label => [note, language?.toUpperCase(), source].nonNulls.join(' · ');
}

/// Puts [all] in the order to show them: by rank, then [language], English,
/// no words, and the rest. Otherwise as they came (best liked first).
List<ArtChoice> sortedChoices(Iterable<ArtChoice> all, String language) {
  int suits(ArtChoice c) => c.language == language ? 0 : switch (c.language) { 'en' => 1, null => 2, _ => 3 };
  final list = all.indexed.toList()
    ..sort((a, b) {
      final r = a.$2.rank.compareTo(b.$2.rank);
      if (r != 0) return r;
      final s = suits(a.$2).compareTo(suits(b.$2));
      return s != 0 ? s : a.$1.compareTo(b.$1);
    });
  final seen = <String>{};
  return [for (final (_, c) in list) if (seen.add(c.full)) c];
}

/// The pictures to choose from for [d], and what went wrong, if anything
/// did. One site failing doesn't hide what the other has.
Future<(List<ArtChoice>, List<String>)> artChoices(Picture kind, Disc d) async {
  final id = d.meta.tmdb;
  if (id == null) return (const <ArtChoice>[], const ['Identify this title first to see the pictures TMDB and fanart.tv have.']);
  final tv = d.meta.isTv, season = d.set?.season;
  final tmdb = await tmdbClient();
  final fanart = await fanartClient();
  final problems = <String>[
    if (tmdb == null && kind != Picture.discArt) 'Add a TMDB API key in Settings to see its pictures.',
    if (fanart == null) 'Add a fanart.tv API key in Settings to see its pictures.',
  ];

  Future<List<ArtChoice>> guarded(Future<List<ArtChoice>> Function() f) async {
    try {
      return await f();
    } on TmdbException catch (e) {
      if (!problems.contains(e.message)) problems.add(e.message);
    } on FanartException catch (e) {
      if (!problems.contains(e.message)) problems.add(e.message);
    }
    return const [];
  }

  try {
    final found = await Future.wait([
      if (tmdb != null && kind != Picture.discArt) guarded(() => tmdb.choices(kind, id, tv: tv, season: season)),
      if (fanart != null)
        guarded(() async {
          if (!tv) return Fanart.choices(await fanart.film(id), kind, disc: d);
          // Nobody's pictures there are of a series' discs.
          if (kind == Picture.discArt || tmdb == null) return const [];
          final tvdb = await tmdb.tvdbId(id);
          return tvdb == null ? const [] : Fanart.choices(await fanart.series(tvdb), kind, disc: d);
        }),
    ]);
    return (sortedChoices(found.expand((l) => l), regionFor(d.meta.region).language), problems);
  } finally {
    tmdb?.close();
    fanart?.close();
  }
}
