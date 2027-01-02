/// Matching discs to films and TV series on TMDB by their names, in the
/// background.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api.dart';
import '../settings.dart';
import 'fanart.dart';
import 'regions.dart';
import 'title_guess.dart';
import 'tmdb.dart';

/// The TMDB client to use, or null when there's no key.
Future<Tmdb?> tmdbClient() async {
  final own = await MetadataPrefs.tmdbKey();
  final key = own.isNotEmpty ? own : builtInTmdbKey;
  return key.isEmpty ? null : Tmdb(key);
}

/// The fanart.tv client to use, or null when there's no key.
Future<Fanart?> fanartClient() async {
  final own = await MetadataPrefs.fanartKey();
  return own.isEmpty && builtInFanartKey.isEmpty ? null : Fanart(ownKey: own);
}

/// How far a title's artwork has been looked for (the server keeps this
/// number with the disc): on TMDB alone, or on fanart.tv as well.
/// For a series, 3 means its own poster was looked for too (its seasons have
/// theirs); fanart.tv is never asked about those.
const artworkTmdb = 1, artworkFanart = 2, artworkShow = 3;

/// [fields] for disc [d], with what fanart.tv has for it. Without it, or when
/// it can't be reached, the rest is as good as before and it's asked again
/// another time.
Future<Map<String, String>> withArtwork(Map<String, String> fields, Fanart? fanart, Disc d,
    {required int tmdb, required bool tv, DiscRegion region = northAmerica}) async {
  // It knows series by another database's numbers, and has no discs of them.
  final out = {...fields, 'artwork': '${tv ? artworkShow : artworkTmdb}'};
  if (tv || fanart == null) return out;
  final Map<String, dynamic> film;
  try {
    film = await fanart.film(tmdb);
  } on FanartException {
    return out;
  }
  final logo = out['logo'] == null ? Fanart.logo(film, region.language) : null;
  final disc = Fanart.disc(film, d.kind, d.set?.disc, region.language);
  if (logo != null) out['fanart_logo'] = logo;
  if (disc != null) out['disc_art'] = disc;
  out['artwork'] = '$artworkFanart';
  return out;
}

/// The search result that is clearly this disc's film, or null when none
/// is close enough to trust without asking.
///
/// [guess] is from the folder's name; its year, when it has one, must
/// agree (within a year). [hintYear] is a softer clue, such as a year in
/// the disc image's own file name: it picks between close titles but
/// doesn't rule any out.
TmdbResult? bestMatch(TitleGuess guess, List<TmdbResult> results, {int? hintYear}) {
  bool near(int? a, int? b) => a != null && b != null && (a - b).abs() <= 1;
  final scored = <(TmdbResult, double, bool)>[]; // result, score, year agrees
  for (final r in results) {
    final sim = [r.title, if (r.originalTitle != null) r.originalTitle!]
        .map((t) => titleSimilarity(guess.title, t))
        .reduce((a, b) => a > b ? a : b);
    if (guess.year != null && !near(r.year, guess.year)) continue;
    final dated = near(r.year, guess.year ?? hintYear);
    // A title that's nearly the same; a looser one only when the year agrees.
    if (sim < (dated ? 0.7 : 0.88)) continue;
    scored.add((r, sim + (dated ? 0.3 : 0), dated));
  }
  if (scored.isEmpty) return null;
  // A film with exactly this title beats any whose title only contains it
  // ("2041: A Moon Voyage" over a documentary about it), whatever the year
  // — unless one of those is far better known ("RVP: Robots vs. Pirates"
  // over an obscure "Robots vs Pirates").
  final exact = scored.where((s) => s.$2 - (s.$3 ? 0.3 : 0) >= 0.999).toList();
  int most(Iterable<(TmdbResult, double, bool)> l) => l.fold(0, (m, s) => s.$1.votes > m ? s.$1.votes : m);
  final exactVotes = most(exact);
  final otherVotes = most(scored.where((s) => !exact.contains(s)));
  final outshone = otherVotes >= 100 && otherVotes >= 10 * (exactVotes < 1 ? 1 : exactVotes);
  if (exact.isNotEmpty && exact.length < scored.length && !outshone) {
    scored
      ..clear()
      ..addAll(exact);
  }
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  final best = scored.first;
  if (scored.length == 1) return best.$1;
  final second = scored[1];
  // Clearly better (a closer title, or the year agreeing): take it.
  if (best.$2 - second.$2 >= 0.1) return best.$1;
  // Films with the same title (remakes, shorts, stage recordings) can only
  // be told apart by how well known they are: take one only when it's by far
  // the best known; otherwise leave it for Identify.
  final close = scored.where((s) => s.$2 >= best.$2 - 0.1).map((s) => s.$1).toList()
    ..sort((a, b) => b.votes != a.votes ? b.votes.compareTo(a.votes) : b.popularity.compareTo(a.popularity));
  final top = close.first, next = close[1];
  final byVotes = top.votes >= 100 && top.votes >= 5 * (next.votes < 1 ? 1 : next.votes);
  final byPopularity = top.votes >= 20 && top.popularity >= 2 && top.popularity >= 5 * next.popularity;
  return top.year != null && (byVotes || byPopularity) ? top : null;
}

/// What to search for a disc: the name of the folder the film or series is
/// in ("Film (1985)", "Some Show"), as the server gives it: the set's name
/// for the discs of a set, else the disc's title.
TitleGuess guessFor(Disc d) => guessTitle(d.set?.name ?? d.title, fallback: d.title);

/// The year in the disc image's own file name, a hint when the folder has
/// none.
int? hintYearFor(Disc d) {
  final name = d.path.split('/').where((p) => p.isNotEmpty).lastOrNull;
  return name == null ? null : yearInFileName(name);
}

/// Other ways to search for [title] when it finds nothing clear: digits
/// for Roman numerals and back ("Part 3" / "Part III"), without the dash
/// ("Die Hard - With a Vengeance"), and the part before it.
List<String> searchVariants(String title) {
  const roman = ['I', 'II', 'III', 'IV', 'V', 'VI', 'VII', 'VIII', 'IX', 'X'];
  final out = <String>[title];
  void add(String s) {
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (s.length >= 2 && !out.contains(s)) out.add(s);
  }

  final undashed = title.replaceAll(RegExp(r'\s+[-–:]\s+'), ' ');
  add(undashed);
  add(undashed.replaceAllMapped(RegExp(r'(?<=\s)([1-9]|10)(?=\s|$)'), (m) => roman[int.parse(m[1]!) - 1]));
  add(undashed.replaceAllMapped(RegExp(r'(?<=\s)(I{1,3}|IV|VI{0,3}|IX|X)(?=\s|$)'),
      (m) => '${roman.indexOf(m[1]!) + 1}'));
  final dash = RegExp(r'\s+[-–:]\s+').firstMatch(title);
  if (dash != null) add(title.substring(0, dash.start));
  // Without the last word, past a misspelling TMDB can't see through
  // ("Johnny Mnenomic").
  final words = undashed.split(' ');
  if (words.length >= 2) add(words.sublist(0, words.length - 1).join(' '));
  return out;
}

/// The TMDB entry a disc's name points to, or null when none is clear.
/// Tries a few spellings of the name, at most five searches; then
/// [nameOnDisc], what a Blu-ray calls itself, if that differs.
Future<TmdbResult?> findMatch(Tmdb tmdb, Disc d, {Future<String?> Function()? nameOnDisc}) async {
  final guess = guessFor(d);
  final hit = await _search(tmdb, d, guess);
  if (hit != null || nameOnDisc == null) return hit;
  final own = await nameOnDisc();
  if (own == null || own.isEmpty) return null;
  final other = guessTitle(own);
  if (other.title.isEmpty || normalizeTitle(other.title) == normalizeTitle(guess.title)) return null;
  return _search(tmdb, d, TitleGuess(other.title, other.year ?? guess.year));
}

Future<TmdbResult?> _search(Tmdb tmdb, Disc d, TitleGuess guess) async {
  if (guess.title.isEmpty) return null;
  final tv = d.set?.tv ?? false;
  final hint = hintYearFor(d);
  Future<List<TmdbResult>> search(String q, int? year) =>
      tv ? tmdb.searchTv(q, year: year) : tmdb.search(q, year: year);
  var searches = 0;
  for (final q in searchVariants(guess.title)) {
    if (searches >= 5) break;
    var results = await search(q, guess.year);
    searches++;
    if (results.isEmpty && guess.year != null && searches < 5) {
      results = await search(q, null);
      searches++;
    }
    final hit = bestMatch(guess, results, hintYear: hint);
    if (hit != null) return hit;
  }
  return null;
}

/// [hit]'s details for disc [d] (for a series, for the disc's season).
Future<Map<String, String>> detailsFor(Tmdb tmdb, TmdbResult hit, Disc d, {DiscRegion region = northAmerica}) =>
    hit.tv ? tmdb.tvDetails(hit.id, season: d.set?.season, region: region) : tmdb.details(hit.id, region: region);

/// Look one disc up and save what was found (or that nothing was).
Future<bool> matchDisc(BeamDiscApi api, Tmdb tmdb, Disc d, {Fanart? fanart}) async {
  final hit = await findMatch(tmdb, d,
      nameOnDisc: d.kind.isBluray ? () async => (await api.structure(d))?.name : null);
  if (hit == null) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await api.saveMeta(d, {'tried': '$now'});
    return false;
  }
  // Automatic matches always use North America; other editions are chosen
  // by the user in Identify.
  await api.saveMeta(d, await withArtwork(await detailsFor(tmdb, hit, d), fanart, d, tmdb: hit.id, tv: hit.tv));
  return true;
}

/// How far the automatic lookups have got: [done] of [total], working on
/// [current].
class MatchProgress {
  const MatchProgress(this.done, this.total, this.current);
  final int done;
  final int total;
  final String current;
}

/// Matches the shelf's unmatched discs one at a time while the shelf is open.
class AutoMatcher {
  AutoMatcher(this.api, {required this.onChanged});
  final BeamDiscApi api;
  final void Function(Disc) onChanged;
  bool _running = false;
  bool _stopped = false;
  List<Disc>? _again;

  /// The lookups in progress (null when none), for the activity panel.
  static final progress = ValueNotifier<MatchProgress?>(null);

  /// Ids of the discs waiting for a lookup in this run, so a disc's page can
  /// say its information is on the way.
  static final queued = ValueNotifier<Set<String>>(const {});

  /// Set by a forced rescan: the next run tries again the discs that found
  /// nothing before, without waiting a week.
  static bool retryNext = false;

  /// Discs nobody has matched or edited, and not tried in the last week.
  static bool wanted(Disc d, {bool retry = false}) {
    if (d.meta.known || d.meta.edited) return false;
    if (d.kind != DiscKind.dvdVideo && d.kind != DiscKind.vcd && d.kind != DiscKind.hddvd && !d.kind.isBluray) return false;
    if (retry) return true;
    final tried = d.meta.tried;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return tried == null || now - tried > 7 * 24 * 3600;
  }

  Future<void> run(List<Disc> discs) async {
    // Discs found while a run is going are looked up when it ends.
    if (_running) {
      _again = discs;
      return;
    }
    if (!await MetadataPrefs.autoMatch()) return;
    final retry = retryNext;
    retryNext = false;
    final todo = discs.where((d) => wanted(d, retry: retry)).toList();
    final fanart = await fanartClient();
    final bare = discs.where((d) => wantsArtwork(d, fanart: fanart != null)).toList();
    final tmdb = todo.isEmpty && bare.isEmpty ? null : await tmdbClient();
    if (tmdb == null) {
      fanart?.close();
      return;
    }
    _running = true;
    queued.value = {for (final d in todo) d.id};
    var done = 0;
    // The discs of a set are looked up once; details once per season.
    final found = <String, TmdbResult?>{};
    final details = <String, Map<String, String>>{};
    try {
      for (final d in todo) {
        if (_stopped) break;
        progress.value = MatchProgress(done, todo.length, d.displayTitle);
        try {
          final key = d.set?.key;
          if (key == null) {
            await matchDisc(api, tmdb, d, fanart: fanart);
          } else {
            final hit = found.containsKey(key) ? found[key] : (found[key] = await findMatch(tmdb, d,
                nameOnDisc: d.kind.isBluray ? () async => (await api.structure(d))?.name : null));
            if (hit == null) {
              await api.saveMeta(d, {'tried': '${DateTime.now().millisecondsSinceEpoch ~/ 1000}'});
            } else {
              final dk = '${hit.id}/${hit.tv ? d.set?.season : ''}';
              await api.saveMeta(
                  d, await withArtwork(details[dk] ??= await detailsFor(tmdb, hit, d), fanart, d, tmdb: hit.id, tv: hit.tv));
            }
          }
          onChanged(d);
          done++;
          queued.value = {...queued.value}..remove(d.id);
        } on TmdbException catch (e) {
          // A bad key or no connection: stop, and try again next time.
          if (e.message.contains('key') || e.message.contains('reach')) break;
          await Future<void>.delayed(const Duration(seconds: 2));
        } on ApiException {
          break;
        }
        // Gentle on TMDB: a few lookups a second at most.
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      await _findArtwork(bare, tmdb, fanart);
    } finally {
      tmdb.close();
      fanart?.close();
      _running = false;
      progress.value = null;
      queued.value = const {};
    }
    final again = _again;
    _again = null;
    if (again != null && !_stopped) await run(again);
  }

  /// A disc whose film is known, but whose artwork hasn't been looked for as
  /// far as it can be: known since before BeamDisc showed logos, or since
  /// before there was a fanart.tv key. A series, also since before it had a
  /// poster apart from its seasons'.
  static bool wantsArtwork(Disc d, {required bool fanart}) =>
      d.meta.tmdb != null && d.meta.artwork < (d.meta.isTv ? artworkShow : fanart ? artworkFanart : artworkTmdb);

  /// Logos and disc art for films that are already known. Nothing else about
  /// them changes.
  Future<void> _findArtwork(List<Disc> discs, Tmdb tmdb, Fanart? fanart) async {
    final arts = <String, Map<String, String>>{};
    var done = 0;
    for (final d in discs) {
      if (_stopped) return;
      progress.value = MatchProgress(done++, discs.length, d.displayTitle);
      try {
        // The list leaves out the edition the film was looked up for.
        final m = await api.meta(d);
        final id = m.tmdb;
        if (id == null || !wantsArtwork(d, fanart: fanart != null)) continue;
        final region = regionFor(m.region);
        final key = '${m.isTv}/$id/${region.code}';
        final asked = !arts.containsKey(key);
        if (asked) {
          final logo = m.isTv ? null : await tmdb.logo(id, tv: false, region: region);
          arts[key] = m.isTv ? await tmdb.showArtwork(id, region: region) : {if (logo != null) 'logo': logo};
        }
        final fields = await withArtwork(arts[key]!, fanart, d, tmdb: id, tv: m.isTv, region: region);
        // Nothing learnt since last time (fanart.tv isn't answering).
        if (int.parse(fields['artwork']!) <= m.artwork) return;
        await api.saveArtwork(d, fields);
        onChanged(d);
        if (asked) await Future<void>.delayed(const Duration(milliseconds: 150));
      } on TmdbException catch (e) {
        if (e.message.contains('key') || e.message.contains('reach')) return;
        await Future<void>.delayed(const Duration(seconds: 2));
      } on ApiException {
        return; // also a server too old to keep artwork
      }
    }
  }

  void stop() => _stopped = true;
}
