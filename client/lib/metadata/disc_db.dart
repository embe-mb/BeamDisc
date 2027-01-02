/// Names for a disc's extras, episodes, chapters and tracks from TheDiscDB
/// (thediscdb.com), a database people fill in with what their discs hold.
///
/// It knows a disc by the sizes of its video files, and that number is all
/// that's sent of the app's own accord (off unless turned on in Settings).
/// Programs that copy DVDs often leave out or shorten files with nothing to
/// see in them, which changes the number. So when the user asks for a DVD,
/// the discs listed for its film (by TMDB's number) are compared with it too.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../api.dart';
import '../disc_names.dart';
import '../settings.dart';
import '../tracks.dart';

class DiscDbException implements Exception {
  DiscDbException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// TheDiscDB's number for a disc: the MD5 of its files' sizes, eight bytes
/// each, in the order of their names. A DVD's files are all of VIDEO_TS, a
/// Blu-ray's its .m2ts clips. Null: not known.
String? discDbHash(DiscStructure s) {
  if (s.fileSizes.isEmpty) return null;
  final b = ByteData(s.fileSizes.length * 8);
  for (var i = 0; i < s.fileSizes.length; i++) {
    b.setInt64(i * 8, s.fileSizes[i], Endian.little);
  }
  return md5.convert(b.buffer.asUint8List()).toString().toUpperCase();
}

class DiscDb {
  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..userAgent = 'BeamDisc';

  static const _disc = 'discs { contentHash format titles { sourceFile duration item { title type season episode chapters { index title } } '
      'tracks { type languageCode name description } } }';
  static const _has = 'discs: { some: { contentHash: { eq: \$h } } }';
  static const _film = 'query(\$h: String!) { found: mediaItems(first: 3, where: { releases: { some: { $_has } } }) '
      '{ nodes { releases { $_disc } } } }';
  static const _box = 'query(\$h: String!) { found: boxsets(first: 3, where: { release: { $_has } }) '
      '{ nodes { release { $_disc } } } }';

  static const _byFilm = 'query(\$h: String!) { found: mediaItems(first: 5, where: { externalids: { tmdb: { eq: \$h } } }) '
      '{ nodes { type releases { $_disc } } } }';

  /// The names for [s], or null when TheDiscDB doesn't have the disc. With
  /// [film], TMDB's number for what's on it, a changed copy is found too.
  Future<Map<String, String>?> names(DiscStructure s, {int? film, bool series = false}) async {
    final hash = discDbHash(s);
    if (hash != null) {
      final names = namesFrom(await _ask(_film, hash), hash, s) ?? namesFrom(await _ask(_box, hash), hash, s);
      if (names != null) return names;
    }
    if (film == null || s.isBluray || s.titles.isEmpty) return null;
    return namesOfCopy(await _ask(_byFilm, '$film'), s, series: series);
  }

  Future<Object?> _ask(String query, String hash) async {
    try {
      return await () async {
        final req = await _http.postUrl(Uri.https('thediscdb.com', '/graphql'));
        req.headers.contentType = ContentType.json;
        req.followRedirects = false;
        req.write(jsonEncode({'query': query, 'variables': {'h': hash}}));
        final res = await req.close();
        final bytes = BytesBuilder(copy: false);
        await for (final part in res) {
          bytes.add(part);
          if (bytes.length > 16 * 1024 * 1024) throw DiscDbException("TheDiscDB's answer was too large.");
        }
        if (res.statusCode != 200) throw DiscDbException('TheDiscDB answered with an error (${res.statusCode}).');
        final j = jsonDecode(utf8.decode(bytes.takeBytes()));
        final data = j is Map ? j['data'] : null;
        if (data is! Map || data['found'] is! Map) throw DiscDbException("TheDiscDB couldn't answer just now.");
        return data['found'];
      }()
          .timeout(const Duration(seconds: 25));
    } on DiscDbException {
      rethrow;
    } on TimeoutException {
      throw DiscDbException('TheDiscDB took too long to answer.');
    } on FormatException {
      throw DiscDbException("TheDiscDB's answer couldn't be read.");
    } on IOException {
      throw DiscDbException("Couldn't reach TheDiscDB.");
    }
  }

  void close() => _http.close(force: true);

  /// What an answer says about the disc with this [hash]. The same disc can
  /// be in several releases: the one that tells most is used.
  static Map<String, String>? namesFrom(Object? found, String hash, DiscStructure s) {
    Map<String, String>? best;
    for (final node in _list(_map(found)['nodes'])) {
      final n = _map(node);
      for (final r in [..._list(n['releases']), n['release']]) {
        for (final d in _list(_map(r)['discs'])) {
          if (_text(_map(d)['contentHash']).toUpperCase() != hash) continue;
          final names = _disced(_map(d), s);
          if (best == null || names.length > best.length) best = names;
        }
      }
    }
    return best;
  }

  /// The same for a DVD whose files were changed by the program that copied
  /// it: from the disc among those of its film that has the same titles.
  static Map<String, String>? namesOfCopy(Object? found, DiscStructure s, {bool series = false}) {
    Map<String, String>? best;
    for (final node in _list(_map(found)['nodes'])) {
      final n = _map(node);
      // TMDB numbers films and series separately.
      if ((_text(n['type']).toLowerCase() == 'series') != series) continue;
      for (final r in _list(n['releases'])) {
        for (final d in _list(_map(r)['discs'])) {
          if (_text(_map(d)['format']).toUpperCase() != 'DVD' || !sameTitles(_map(d), s)) continue;
          final names = _disced(_map(d), s);
          if (best == null || names.length > best.length) best = names;
        }
      }
    }
    return best;
  }

  /// Whether each title of [disc] is on [s] too, under the same number and
  /// as long. Few titles could be chance: there must be four different
  /// lengths. (No wrong one among 2,070 DVDs listed and 328 others.)
  static bool sameTitles(Map<Object?, Object?> disc, DiscStructure s) {
    final lengths = <int>{};
    for (final v in _list(disc['titles'])) {
      final n = int.tryParse(_text(_map(v)['sourceFile']));
      final seconds = _seconds(_text(_map(v)['duration']));
      final ours = n == null ? null : s.titleOf(n);
      if (ours == null || seconds == null || !_asLong(ours, seconds, s)) return false;
      lengths.add((seconds / 3).round());
    }
    return lengths.length >= 4;
  }

  /// Whether [seconds] is how long the database would say [t] is. It leaves
  /// a little off a DVD's titles, and more off a long one.
  static bool _asLong(DiscTitle t, int seconds, DiscStructure s) {
    final more = t.seconds - seconds;
    return s.isBluray ? more.abs() <= 3 : more >= -3 && more <= math.max(3, t.seconds * 0.004);
  }

  static Map<String, String> _disced(Map<Object?, Object?> disc, DiscStructure s) {
    final out = <String, String>{};
    for (final v in _list(disc['titles'])) {
      final theirs = _map(v);
      final n = int.tryParse(RegExp(r'^(\d{1,5})(\.mpls)?$').firstMatch(_text(theirs['sourceFile']).toLowerCase())?[1] ?? '');
      final ours = n == null ? null : s.titleOf(n);
      final seconds = _seconds(_text(theirs['duration']));
      // The number alone could mean something else: the length must agree.
      if (ours == null || seconds == null || !_asLong(ours, seconds, s)) continue;
      final item = _map(theirs['item']);
      if (_titleName(item) case final name?) out[DiscNames.titleKey(ours)] ??= name;
      final chapters = [for (final c in _list(item['chapters'])) _map(c)];
      // More than there are here: they'd belong somewhere else.
      if (chapters.length <= ours.chapters) {
        for (final c in chapters) {
          final i = c['index'], name = cleanName(_text(c['title']));
          // "Chapter 5" says nothing new.
          if (i is! int || i < 1 || i > ours.chapters || name.isEmpty || RegExp(r'^(chapter\s*)?\d+$', caseSensitive: false).hasMatch(name)) continue;
          out[DiscNames.chapterKey(ours, i)] ??= name;
        }
      }
      final tracks = [for (final t in _list(theirs['tracks'])) _map(t)];
      for (final (type, mine) in [('audio', ours.audio), ('sub', ours.subs)]) {
        // A copy of the playlist can have its tracks in another order.
        if (ours.n != n) continue;
        final of = [for (final t in tracks) if (_text(t['type']) == (type == 'audio' ? 'Audio' : 'Subtitles')) t];
        final same = matchTracks(of, mine);
        if (same == null) continue;
        for (var i = 0; i < mine.length; i++) {
          final name = cleanName(_text(same[i]['description']));
          final key = DiscNames.trackKey(ours, type, mine[i].id);
          // Many only say the language, which the disc does already.
          if (name.isEmpty || key == null || name.toLowerCase() == languageName(mine[i].lang).toLowerCase()) continue;
          out[key] = name;
        }
      }
    }
    return out;
  }

  static String? _titleName(Map<Object?, Object?> item) {
    final name = cleanName(_text(item['title']));
    final type = _text(item['type']);
    if (type == 'Episode') {
      final number = int.tryParse('${item['episode'] ?? ''}');
      if (number == null) return name.isEmpty ? null : name;
      return name.isEmpty ? 'Episode $number' : cleanName('$number. $name');
    }
    // The film goes by its own name already.
    return name.isEmpty || type == 'MainMovie' ? null : name;
  }

  /// Which of [theirs] is each of [ours], or null when that isn't certain.
  /// MakeMKV, which the database is made with, lists some twice: the plain
  /// sound inside a lossless track, and a picture subtitle's forced lines.
  static List<Map<Object?, Object?>>? matchTracks(List<Map<Object?, Object?>> theirs, List<DiscTrack> ours) {
    if (ours.isEmpty) return null;
    bool fits(List<Map<Object?, Object?>> l) =>
        l.length == ours.length && [for (var i = 0; i < l.length; i++) _lang(_text(l[i]['languageCode'])) == _lang(ours[i].lang)].every((x) => x);
    if (fits(theirs)) return theirs;
    // Captions inside a DVD's video aren't a track of their own here.
    final tracks = [for (final t in theirs) if (_text(t['name']) != 'Closed Captions') t];
    if (tracks.length < theirs.length) return matchTracks(tracks, ours);
    final single = <Map<Object?, Object?>>[];
    for (final t in theirs) {
      final before = single.isEmpty ? const <Object?, Object?>{} : single.last;
      final was = _text(before['name']), name = _text(t['name']);
      final inside = _text(before['languageCode']) == _text(t['languageCode']) &&
          (was.contains('TrueHD') && name == 'Dolby Digital' || was.startsWith('DTS-HD') && name == 'DTS');
      // Only one of them: a separate Dolby Digital track can follow.
      if (inside && !identical(before['_core'], true)) {
        single.last = {...before, '_core': true};
      } else {
        single.add(t);
      }
    }
    if (fits(single)) return single;
    if (theirs.length == ours.length * 2) {
      final first = [for (var i = 0; i < theirs.length; i += 2) theirs[i]];
      final second = [for (var i = 1; i < theirs.length; i += 2) theirs[i]];
      if (fits(first) && fits(second)) return first;
    }
    return null;
  }

  static String _lang(String code) => code.isEmpty || code == 'und' ? '' : languageName(code);

  /// "1:56:20" or "0:16".
  static int? _seconds(String v) {
    final parts = [for (final p in v.split(':')) int.tryParse(p.split('.').first)];
    if (parts.length < 2 || parts.length > 3 || parts.contains(null)) return null;
    return parts.fold<int>(0, (a, b) => a * 60 + b!);
  }

  static Map<Object?, Object?> _map(Object? v) => v is Map ? v : const {};
  static List<Object?> _list(Object? v) => v is List ? v : const [];
  static String _text(Object? v) => v is String ? v : '';
}

/// Look [d] up on TheDiscDB and have the server keep what it says. Returns
/// the disc's names now. [asked]: by the user, so the film may be named.
Future<DiscNames> lookUpNames(BeamDiscApi api, Disc d, DiscStructure s, {bool asked = true}) async {
  final db = DiscDb();
  try {
    final names = await db.names(s, film: asked ? d.meta.tmdb : null, series: d.meta.isTv);
    try {
      return await api.saveNames(d, names ?? const {}, found: true, listed: names != null);
    } on ApiException {
      // A server from before chapters had names takes the others.
      if (names == null || !names.keys.any(DiscNames.isChapter)) rethrow;
      return await api.saveNames(d, {...names}..removeWhere((k, _) => DiscNames.isChapter(k)), found: true, listed: true);
    }
  } finally {
    db.close();
  }
}

final _tried = <String>{};
Future<void> _queue = Future.value();

/// Look [d] up if that's wanted and hasn't been done, one disc at a time.
/// Null: nothing new. A failure only means there are no names; it's tried
/// again another time the app runs.
Future<DiscNames?> lookUpWhenDue(BeamDiscApi api, Disc d, DiscStructure s) async {
  if (!api.isAdmin || s.fileSizes.isEmpty || !namesDue(s.names, DateTime.now()) || !await MetadataPrefs.discDb()) return null;
  if (!_tried.add(d.id)) return null;
  final done = Completer<DiscNames?>();
  _queue = _queue.then((_) async {
    try {
      done.complete(await lookUpNames(api, d, s, asked: false));
    } on Exception {
      done.complete(null);
    }
  });
  return done.future;
}

/// Whether to look a disc up of the app's own accord: once, and again after
/// a month if it wasn't there yet.
bool namesDue(DiscNames? n, DateTime now) =>
    n != null && (n.lookedUp == null || !n.listed && now.difference(n.lookedUp!) > const Duration(days: 30));
