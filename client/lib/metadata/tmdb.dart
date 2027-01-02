/// Film and TV series metadata and artwork from The Movie Database (TMDB).
///
/// Needs a TMDB API key: built in with --dart-define=TMDB_API_KEY=..., or
/// entered in Settings. Either a v3 key (32 hex characters, sent as a query
/// parameter) or a v4 read access token (sent as a bearer token).
///
/// This product uses the TMDB API but is not endorsed or certified by TMDB.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../api.dart' show Picture;
import 'art_choices.dart';
import 'regions.dart';

const builtInTmdbKey = String.fromEnvironment('TMDB_API_KEY');

/// Where artwork comes from. The server only stores the path part, so this
/// is the only host the app ever loads artwork from.
String tmdbImage(String path, {String size = 'w342'}) => 'https://image.tmdb.org/t/p/$size$path';

/// The artwork paths the server accepts (see server/src/meta.rs).
final _imagePath = RegExp(r'^/[A-Za-z0-9_-]{1,80}\.(jpg|jpeg|png|webp)$');

class TmdbException implements Exception {
  TmdbException(this.message);
  final String message;
  @override
  String toString() => message;
}

class TmdbResult {
  const TmdbResult(
      {required this.id,
      required this.title,
      this.originalTitle,
      this.year,
      this.poster,
      this.overview = '',
      this.popularity = 0,
      this.votes = 0,
      this.tv = false});
  final int id;
  final String title;
  final String? originalTitle;
  final int? year;
  final String? poster;
  final String overview;
  final double popularity;

  /// How many people have rated it on TMDB: a steadier sign of how well
  /// known it is than [popularity], which follows the news.
  final int votes;

  /// A TV series rather than a film.
  final bool tv;
}

class Tmdb {
  Tmdb(this.key);

  final String key;
  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 8);

  bool get _isToken => key.length > 40;

  Future<Map<String, dynamic>> _get(String path, Map<String, String> query, DiscRegion? region) async {
    final q = {...query, if (region != null) 'language': region.code, if (!_isToken) 'api_key': key};
    final uri = Uri.https('api.themoviedb.org', '/3$path', q);
    try {
      final req = await _http.getUrl(uri);
      if (_isToken) req.headers.set('Authorization', 'Bearer $key');
      req.headers.set('Accept', 'application/json');
      final res = await req.close().timeout(const Duration(seconds: 15));
      // Bounded: a film's details with credits are well under this.
      final bytes = <int>[];
      await for (final chunk in res) {
        bytes.addAll(chunk);
        if (bytes.length > 2 * 1024 * 1024) throw TmdbException('TMDB sent too much');
      }
      if (res.statusCode == 401) throw TmdbException('TMDB refused the API key');
      if (res.statusCode == 429) throw TmdbException('TMDB asked to slow down; try again shortly');
      if (res.statusCode >= 400) throw TmdbException('TMDB error ${res.statusCode}');
      final j = jsonDecode(utf8.decode(bytes));
      if (j is! Map<String, dynamic>) throw TmdbException('Unexpected answer from TMDB');
      return j;
    } on SocketException {
      throw TmdbException("Can't reach TMDB");
    } on TimeoutException {
      throw TmdbException('TMDB took too long to answer');
    } on FormatException {
      throw TmdbException('Unexpected answer from TMDB');
    }
  }

  /// Films by title, named and described in [region]'s language.
  Future<List<TmdbResult>> search(String title, {int? year, DiscRegion region = northAmerica}) async {
    final j = await _get('/search/movie', {
      'query': title,
      'include_adult': 'false',
      if (year != null) 'year': '$year',
    }, region);
    final results = j['results'];
    if (results is! List) return const [];
    return [
      for (final r in results.take(20))
        if (r is Map && r['id'] is int && r['title'] is String)
          TmdbResult(
            id: r['id'] as int,
            title: r['title'] as String,
            originalTitle: r['original_title'] as String?,
            year: _year(r['release_date']),
            poster: _image(r['poster_path']),
            overview: (r['overview'] as String?) ?? '',
            popularity: (r['popularity'] as num?)?.toDouble() ?? 0,
            votes: (r['vote_count'] as num?)?.toInt() ?? 0,
          ),
    ];
  }

  /// TV series by name, named and described in [region]'s language.
  /// [year] is the year the series began.
  Future<List<TmdbResult>> searchTv(String name, {int? year, DiscRegion region = northAmerica}) async {
    final j = await _get('/search/tv', {
      'query': name,
      'include_adult': 'false',
      if (year != null) 'first_air_date_year': '$year',
    }, region);
    final results = j['results'];
    if (results is! List) return const [];
    return [
      for (final r in results.take(20))
        if (r is Map && r['id'] is int && r['name'] is String)
          TmdbResult(
            id: r['id'] as int,
            title: r['name'] as String,
            originalTitle: r['original_name'] as String?,
            year: _year(r['first_air_date']),
            poster: _image(r['poster_path']),
            overview: (r['overview'] as String?) ?? '',
            popularity: (r['popularity'] as num?)?.toDouble() ?? 0,
            votes: (r['vote_count'] as num?)?.toInt() ?? 0,
            tv: true,
          ),
    ];
  }

  /// A series' details for one of its seasons, as the server's metadata
  /// fields: the series' name and year, the season's own description and
  /// poster when it has them. Season numbers TMDB doesn't know fall back to
  /// the series alone.
  Future<Map<String, String>> tvDetails(int id, {int? season, DiscRegion region = northAmerica}) async {
    final show = await _get('/tv/$id', {
      'append_to_response': 'aggregate_credits,content_ratings,images,translations,external_ids',
      'include_image_language': _imageLanguages(region),
    }, region);
    Map<String, dynamic>? s;
    if (season != null) {
      try {
        s = await _get('/tv/$id/season/$season', const {}, region);
      } on TmdbException catch (e) {
        if (!e.message.contains('404')) rethrow;
      }
    }
    return tvDetailsFromJson(show, s, id, region);
  }

  /// [tvDetails] from TMDB's answers (split out so it can be tested offline).
  static Map<String, String> tvDetailsFromJson(
      Map<String, dynamic> j, Map<String, dynamic>? season, int id, DiscRegion region) {
    String? s(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
    final na = region.code == northAmerica.code ? null : _translation(j['translations'], northAmerica);
    final credits = j['aggregate_credits'] is Map ? j['aggregate_credits'] as Map : const {};
    final actors = [
      for (final c in ((credits['cast'] as List?) ?? const []).take(8))
        if (c is Map && c['name'] is String) c['name'] as String,
    ];
    List<String> names(Object? list, [int take = 3]) => [
          for (final x in ((list as List?) ?? const []).take(take))
            if (x is Map && x['name'] is String) x['name'] as String,
        ];
    final votes = (j['vote_count'] as num?) ?? 0;
    final rating = (j['vote_average'] as num?)?.toDouble();
    final runtimes = j['episode_run_time'];
    final runtime = runtimes is List && runtimes.isNotEmpty && runtimes.first is int ? runtimes.first as int : null;
    final title = s(j['name']);
    final original = s(j['original_name']);
    String? cert;
    final ratings = j['content_ratings'] is Map ? (j['content_ratings'] as Map)['results'] : null;
    if (ratings is List) {
      for (final r in ratings) {
        if (r is Map && r['iso_3166_1'] == region.country && r['rating'] is String && (r['rating'] as String).trim().isNotEmpty) {
          cert = (r['rating'] as String).trim();
          break;
        }
      }
    }
    final ext = j['external_ids'] is Map ? j['external_ids'] as Map : const {};
    final imdb = s(ext['imdb_id']);
    return _clean({
      'title': title,
      if (original != null && original != title) 'original_title': original,
      'year': _year(s(j['first_air_date']))?.toString(),
      'release': s(season?['air_date']) ?? s(j['first_air_date']),
      'runtime': runtime != null && runtime > 0 ? '$runtime' : null,
      'rating': votes > 0 && rating != null ? rating.toStringAsFixed(1) : null,
      'certification': cert,
      'genres': names(j['genres'], 6).join(', '),
      'tagline': s(j['tagline']) ?? s(na?['tagline']),
      'overview': s(season?['overview']) ?? s(j['overview']) ?? s(na?['overview']),
      'director': names(j['created_by']).join(', '),
      'cast': actors.join(', '),
      'studio': names(j['networks'], 2).join(', '),
      'tmdb': '$id',
      'imdb': imdb != null && RegExp(r'^tt\d+$').hasMatch(imdb) ? imdb : null,
      'poster': _image(season?['poster_path']) ?? _poster(j['images'], region.language) ?? _image(j['poster_path']),
      'show_poster': _poster(j['images'], region.language) ?? _image(j['poster_path']),
      'backdrop': _image(j['backdrop_path']),
      'logo': _logo(j['images'], region.language),
      'media': 'tv',
      'season_name': s(season?['name']),
      'source': 'tmdb',
      'region': region.code,
    });
  }

  /// A film's details as the server's metadata fields (meta.rs), already in
  /// the shapes it accepts, for [region]'s edition: its language's title,
  /// description and poster, and that country's release date and age
  /// rating. Text TMDB has no translation for comes from North America.
  Future<Map<String, String>> details(int id, {DiscRegion region = northAmerica}) async {
    final j = await _get('/movie/$id', {
      'append_to_response': 'credits,release_dates,images,translations',
      'include_image_language': _imageLanguages(region),
    }, region);
    return detailsFromJson(j, id, region);
  }

  /// [details] from TMDB's answer (split out so it can be tested offline).
  static Map<String, String> detailsFromJson(Map<String, dynamic> j, int id, DiscRegion region) {
    String? s(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
    final na = region.code == northAmerica.code ? null : _translation(j['translations'], northAmerica);
    final crew = (j['credits'] is Map ? (j['credits'] as Map)['crew'] : null) as List? ?? const [];
    final cast = (j['credits'] is Map ? (j['credits'] as Map)['cast'] : null) as List? ?? const [];
    final directors = [
      for (final c in crew)
        if (c is Map && c['job'] == 'Director' && c['name'] is String) c['name'] as String,
    ];
    final actors = [
      for (final c in cast.take(8))
        if (c is Map && c['name'] is String) c['name'] as String,
    ];
    final genres = [
      for (final g in (j['genres'] as List? ?? const []))
        if (g is Map && g['name'] is String) g['name'] as String,
    ];
    final studios = [
      for (final c in (j['production_companies'] as List? ?? const []).take(2))
        if (c is Map && c['name'] is String) c['name'] as String,
    ];
    final votes = (j['vote_count'] as num?) ?? 0;
    final rating = (j['vote_average'] as num?)?.toDouble();
    final year = _year(s(j['release_date']));
    final release = _countryRelease(j['release_dates'], region.country) ?? s(j['release_date']);
    final title = s(j['title']);
    final original = s(j['original_title']);
    return _clean({
      'title': title,
      if (original != null && original != title) 'original_title': original,
      'year': year?.toString(),
      'release': release,
      'runtime': (j['runtime'] is int && (j['runtime'] as int) > 0) ? '${j['runtime']}' : null,
      'rating': votes > 0 && rating != null ? rating.toStringAsFixed(1) : null,
      'certification': _certification(j['release_dates'], region.country),
      'genres': genres.join(', '),
      'tagline': s(j['tagline']) ?? s(na?['tagline']),
      'overview': s(j['overview']) ?? s(na?['overview']),
      'director': directors.take(3).join(', '),
      'cast': actors.join(', '),
      'studio': studios.join(', '),
      'tmdb': '$id',
      'imdb': s(j['imdb_id']),
      'poster': _poster(j['images'], region.language) ?? _image(j['poster_path']),
      'backdrop': _image(j['backdrop_path']),
      'logo': _logo(j['images'], region.language),
      'source': 'tmdb',
      'region': region.code,
    });
  }

  /// The logo alone, for a film or series whose details are already known.
  Future<String?> logo(int id, {required bool tv, DiscRegion region = northAmerica}) async => _logo(
      await _get('/${tv ? 'tv' : 'movie'}/$id/images', {'include_image_language': _imageLanguages(region)}, region),
      region.language);

  /// The logo and poster of a whole series whose details are already known.
  Future<Map<String, String>> showArtwork(int id, {DiscRegion region = northAmerica}) async {
    final j = await _get(
        '/tv/$id', {'append_to_response': 'images', 'include_image_language': _imageLanguages(region)}, region);
    return _clean({
      'logo': _logo(j['images'], region.language),
      'show_poster': _poster(j['images'], region.language) ?? _image(j['poster_path']),
    });
  }

  /// Every poster or logo of a film or series, best liked first. For a
  /// season, its own posters come before the series'.
  Future<List<ArtChoice>> choices(Picture kind, int id, {required bool tv, int? season}) async {
    // (Without a language, TMDB sends the pictures in all of them.)
    final all = await _get('/${tv ? 'tv' : 'movie'}/$id/images', const {}, null);
    Map<String, dynamic>? own;
    if (tv && season != null && kind == Picture.poster) {
      try {
        own = await _get('/tv/$id/season/$season/images', const {}, null);
      } on TmdbException catch (e) {
        if (!e.message.contains('404')) rethrow;
      }
    }
    return [
      if (own != null) ...choicesFromJson(own, kind),
      ...choicesFromJson(all, kind, note: own == null ? null : 'Series', rank: own == null ? 0 : 1),
    ];
  }

  /// [choices] from TMDB's answer.
  static List<ArtChoice> choicesFromJson(Object? images, Picture kind, {String? note, int rank = 0}) {
    final list = images is Map ? images[kind == Picture.logo ? 'logos' : 'posters'] : null;
    if (list is! List) return const [];
    double votes(Map p) => p['vote_average'] is num ? (p['vote_average'] as num).toDouble() : 0;
    final fit = [for (final p in list) if (p is Map && _image(p['file_path']) != null) p]
      ..sort((a, b) => votes(b).compareTo(votes(a)));
    return [
      for (final p in fit)
        ArtChoice(
          thumb: tmdbImage(p['file_path'] as String, size: kind == Picture.logo ? 'w300' : 'w185'),
          full: tmdbImage(p['file_path'] as String, size: kind == Picture.logo ? 'w500' : 'w780'),
          source: 'TMDB',
          language: p['iso_639_1'] is String ? p['iso_639_1'] as String : null,
          note: note,
          rank: rank,
        ),
    ];
  }

  /// The number fanart.tv knows a series by.
  Future<int?> tvdbId(int id) async {
    final n = (await _get('/tv/$id/external_ids', const {}, null))['tvdb_id'];
    return n is int && n > 0 ? n : null;
  }

  static String _imageLanguages(DiscRegion region) => {region.language, 'en', 'null'}.join(',');

  void close() => _http.close(force: true);

  static int? _year(Object? date) {
    if (date is! String || date.length < 4) return null;
    final y = int.tryParse(date.substring(0, 4));
    return y != null && y >= 1870 && y <= 2200 ? y : null;
  }

  static String? _image(Object? p) => p is String && _imagePath.hasMatch(p) ? p : null;

  /// The best-voted poster in [language], if TMDB has one.
  static String? _poster(Object? images, String language) => _bestImage(images, 'posters', language);

  /// The best-voted logo in [language], else in English, else one marked as
  /// having no language. (A few are SVG drawings, which _image leaves out.)
  static String? _logo(Object? images, String language) =>
      _bestImage(images, 'logos', language) ?? _bestImage(images, 'logos', 'en') ?? _bestImage(images, 'logos', null);

  static String? _bestImage(Object? images, String kind, String? language) {
    final posters = images is Map ? images[kind] : null;
    if (posters is! List) return null;
    String? best;
    var bestVotes = -1.0;
    for (final p in posters) {
      if (p is! Map || p['iso_639_1'] != language) continue;
      final path = _image(p['file_path']);
      final v = (p['vote_average'] as num?)?.toDouble() ?? 0;
      if (path != null && v > bestVotes) {
        best = path;
        bestVotes = v;
      }
    }
    return best;
  }

  /// The text TMDB has for [region]'s language and country.
  static Map? _translation(Object? translations, DiscRegion region) {
    final list = translations is Map ? translations['translations'] : null;
    if (list is! List) return null;
    for (final t in list) {
      if (t is Map && t['iso_639_1'] == region.language && t['iso_3166_1'] == region.country && t['data'] is Map) {
        return t['data'] as Map;
      }
    }
    return null;
  }

  /// When the film opened in [country]: its first theatrical release there,
  /// else its first release of any kind there.
  static String? _countryRelease(Object? releaseDates, String country) {
    final results = releaseDates is Map ? releaseDates['results'] : null;
    if (results is! List) return null;
    String? theatrical, any;
    for (final r in results) {
      if (r is! Map || r['iso_3166_1'] != country || r['release_dates'] is! List) continue;
      for (final d in r['release_dates'] as List) {
        final date = d is Map && d['release_date'] is String ? d['release_date'] as String : '';
        if (date.length < 10 || !RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(date)) continue;
        final day = date.substring(0, 10);
        if (any == null || day.compareTo(any) < 0) any = day;
        if ((d['type'] == 3 || d['type'] == 2) && (theatrical == null || day.compareTo(theatrical) < 0)) {
          theatrical = day;
        }
      }
    }
    return theatrical ?? any;
  }

  /// [country]'s age rating ("PG-13", "R15+"), from the theatrical or first
  /// release that has one. None if TMDB has none for that country.
  static String? _certification(Object? releaseDates, String country) {
    final results = releaseDates is Map ? releaseDates['results'] : null;
    if (results is! List) return null;
    for (final r in results) {
      if (r is! Map || r['iso_3166_1'] != country || r['release_dates'] is! List) continue;
      for (final d in r['release_dates'] as List) {
        final c = d is Map ? d['certification'] : null;
        if (c is String && c.trim().isNotEmpty) return c.trim();
      }
    }
    return null;
  }
}

/// Fit values to the server's limits (meta.rs): no control characters, no
/// line breaks outside the overview, nothing too long. Empty values go.
Map<String, String> _clean(Map<String, String?> m) {
  const limits = {
    'title': 300, 'original_title': 300, 'season_name': 300, 'certification': 20, 'genres': 300, 'tagline': 500,
    'overview': 5000, 'director': 300, 'cast': 1000, 'studio': 300,
  };
  final out = <String, String>{};
  m.forEach((k, v) {
    if (v == null) return;
    var t = k == 'overview'
        ? v.replaceAll('\r\n', '\n').replaceAll(RegExp(r'[\x00-\x09\x0B-\x1F\x7F]'), ' ')
        : v.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ');
    t = t.trim();
    final max = limits[k];
    if (max != null && t.runes.length > max) t = '${String.fromCharCodes(t.runes.take(max - 1))}…';
    if (t.isNotEmpty) out[k] = t;
  });
  return out;
}
