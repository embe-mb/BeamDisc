/// Pictures of discs, and logos the film database lacks, from fanart.tv.
///
/// Needs a fanart.tv API key: the user's own, entered in Settings, or one
/// built in with --dart-define=FANART_API_KEY=... Without one, films simply
/// have no disc art of their own accord.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../api.dart';
import 'art_choices.dart';

const builtInFanartKey = String.fromEnvironment('FANART_API_KEY');

/// The server only stores the path part, so this is the only host such
/// artwork is ever loaded from.
String fanartImage(String path) => 'https://assets.fanart.tv$path';

/// The paths the server accepts (see server/src/meta.rs).
final _path = RegExp(r'^/fanart(/[A-Za-z0-9_-]+)+\.(png|jpg)$');

class FanartException implements Exception {
  FanartException(this.message, {this.refused = false});
  final String message;

  /// The key was refused: asking about other films won't help.
  final bool refused;
  @override
  String toString() => message;
}

class Fanart {
  Fanart({this.ownKey = '', this.appKey = builtInFanartKey});
  final String ownKey;
  final String appKey;
  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..userAgent = 'BeamDisc';
  final _known = <String, Map<String, dynamic>>{};

  /// Everything there is for the film with this TMDB id (once per film).
  Future<Map<String, dynamic>> film(int tmdb) => _get('movies/$tmdb');

  /// The same for a series, by its TheTVDB number.
  Future<Map<String, dynamic>> series(int tvdb) => _get('tv/$tvdb');

  Future<Map<String, dynamic>> _get(String what) async {
    if (_known[what] case final f?) return f;
    final uri = Uri.https('webservice.fanart.tv', '/v3/$what', {
      if (appKey.isNotEmpty) 'api_key': appKey,
      if (ownKey.isNotEmpty) 'client_key': ownKey,
    });
    try {
      return _known[what] = await () async {
        final res = await (await _http.getUrl(uri)).close();
        final bytes = <int>[];
        await for (final part in res) {
          bytes.addAll(part);
          if (bytes.length > 4 * 1024 * 1024) throw FanartException('fanart.tv sent too much');
        }
        final Object? j;
        try {
          j = jsonDecode(utf8.decode(bytes));
        } on FormatException {
          throw FanartException('Unexpected answer from fanart.tv');
        }
        final error = j is Map ? '${j['error'] ?? j['error message'] ?? ''}'.toLowerCase() : '';
        if (res.statusCode == 401 || res.statusCode == 403 || error.contains('key')) {
          throw FanartException('fanart.tv refused the API key', refused: true);
        }
        // A film nobody has added pictures for.
        if (res.statusCode == 404) return <String, dynamic>{};
        if (res.statusCode != 200 || j is! Map<String, dynamic>) {
          throw FanartException('fanart.tv error ${res.statusCode}');
        }
        return j;
      }()
          .timeout(const Duration(seconds: 15));
    } on SocketException {
      throw FanartException("Can't reach fanart.tv");
    } on HttpException {
      throw FanartException("Can't reach fanart.tv");
    } on TimeoutException {
      throw FanartException('fanart.tv took too long to answer');
    }
  }

  void close() => _http.close(force: true);

  static String? _pathOf(Object? picture) {
    final u = picture is Map && picture['url'] is String ? Uri.tryParse(picture['url'] as String) : null;
    return u != null && u.host == 'assets.fanart.tv' && u.path.length <= 200 && _path.hasMatch(u.path) ? u.path : null;
  }

  static int _likes(Map p) => int.tryParse('${p['likes']}') ?? 0;

  /// How well a picture's language suits [language]: its own, then English,
  /// then one without words. 0: another language.
  static int _suits(Map p, String language) => switch (p['lang']) {
        final l when l == language => 3,
        'en' => 2,
        null || '' || '00' => 1,
        _ => 0,
      };

  static String? _best(Iterable<Map> all, String language) {
    final fit = all.where((p) => _pathOf(p) != null && _suits(p, language) > 0).toList()
      ..sort((a, b) {
        final l = _suits(b, language).compareTo(_suits(a, language));
        return l != 0 ? l : _likes(b).compareTo(_likes(a));
      });
    return _pathOf(fit.firstOrNull);
  }

  static List<Map> _list(Map<String, dynamic> film, String key) =>
      film[key] is List ? (film[key] as List).whereType<Map>().toList() : const [];

  /// Every picture of one kind for the user to choose from, best liked first.
  /// [from] is what [film] or [series] gave for [disc].
  static List<ArtChoice> choices(Map<String, dynamic> from, Picture kind, {required Disc disc}) {
    final season = disc.set?.season;
    final out = <ArtChoice>[];
    void add(String key, {int rank = 0, String? Function(Map p)? note, int Function(Map p)? rankOf, bool Function(Map p)? where}) {
      final all = _list(from, key).where((p) => _pathOf(p) != null && (where == null || where(p))).toList()
        ..sort((a, b) => _likes(b).compareTo(_likes(a)));
      for (final p in all) {
        final path = _pathOf(p)!;
        final lang = p['lang'];
        out.add(ArtChoice(
          thumb: fanartImage(path.replaceFirst('/fanart/', '/preview/')),
          full: fanartImage(path),
          source: 'fanart.tv',
          language: lang is String && lang.isNotEmpty && lang != '00' ? lang : null,
          note: note?.call(p),
          rank: rankOf?.call(p) ?? rank,
        ));
      }
    }

    switch (kind) {
      case Picture.poster:
        add('movieposter');
        if (season != null) add('seasonposter', where: (p) => '${p['season']}' == '$season');
        add('tvposter', rank: season == null ? 0 : 1, note: season == null ? null : (_) => 'Series');
      case Picture.showPoster:
        add('tvposter');
      case Picture.logo:
        for (final k in const ['hdmovielogo', 'movielogo', 'hdtvlogo', 'clearlogo']) {
          add(k);
        }
      case Picture.discArt:
        final types = switch (disc.kind) {
          DiscKind.dvdVideo => const ['dvd'],
          DiscKind.bluray => const ['bluray'],
          DiscKind.uhd => const ['4k', 'uhd', '4kuhd'],
          _ => const <String>[],
        };
        String type(Map p) => '${p['disc_type'] ?? ''}'.toLowerCase();
        int number(Map p) => int.tryParse('${p['disc'] ?? 1}') ?? 1;
        // This very disc's first; then its format's; then the rest.
        add('moviedisc',
            rankOf: (p) => (types.contains(type(p)) ? 0 : 2) + (number(p) == (disc.set?.disc ?? 1) ? 0 : 1),
            note: (p) => [
                  switch (type(p)) {
                    'dvd' => 'DVD',
                    'bluray' => 'Blu-ray',
                    '3d' => '3D Blu-ray',
                    '4k' || 'uhd' || '4kuhd' => '4K',
                    _ => null,
                  },
                  if (number(p) > 1) 'Disc ${number(p)}',
                ].nonNulls.join(' · ').nullIfEmpty);
    }
    return out;
  }

  static String? logo(Map<String, dynamic> film, String language) =>
      _best(_list(film, 'hdmovielogo'), language) ?? _best(_list(film, 'movielogo'), language);

  /// A picture of this very disc: a DVD's is never shown for a Blu-ray, nor
  /// the first disc's for the second.
  static String? disc(Map<String, dynamic> film, DiscKind kind, int? number, String language) {
    final types = switch (kind) {
      DiscKind.dvdVideo => const ['dvd'],
      DiscKind.bluray => const ['bluray'],
      DiscKind.uhd => const ['4k', 'uhd', '4kuhd', 'bluray'],
      _ => const <String>[],
    };
    final all = _list(film, 'moviedisc').where((p) => '${p['disc'] ?? 1}' == '${number ?? 1}').toList();
    for (final t in types) {
      final hit = _best(all.where((p) => '${p['disc_type']}'.toLowerCase() == t), language);
      if (hit != null) return hit;
    }
    return null;
  }
}

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}
