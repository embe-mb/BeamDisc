/// Matching discs to films and TV series on TMDB by their names, in the
/// background.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api.dart';
import '../settings.dart';
import 'regions.dart';
import 'title_guess.dart';
import 'tmdb.dart';

/// The TMDB client to use, or null when there's no key.
Future<Tmdb?> tmdbClient() async {
  final own = await MetadataPrefs.tmdbKey();
  final key = own.isNotEmpty ? own : builtInTmdbKey;
  return key.isEmpty ? null : Tmdb(key);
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
/// Tries a few spellings of the name, at most five searches.
Future<TmdbResult?> findMatch(Tmdb tmdb, Disc d) async {
  final guess = guessFor(d);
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
Future<bool> matchDisc(BeamDiscApi api, Tmdb tmdb, Disc d) async {
  final hit = await findMatch(tmdb, d);
  if (hit == null) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await api.saveMeta(d, {'tried': '$now'});
    return false;
  }
  // Automatic matches always use North America; other editions are chosen
  // by the user in Identify.
  await api.saveMeta(d, await detailsFor(tmdb, hit, d));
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
    if (d.kind != DiscKind.dvdVideo && d.kind != DiscKind.bluray) return false;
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
    if (todo.isEmpty) return;
    final tmdb = await tmdbClient();
    if (tmdb == null) return;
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
            await matchDisc(api, tmdb, d);
          } else {
            final hit = found.containsKey(key) ? found[key] : (found[key] = await findMatch(tmdb, d));
            if (hit == null) {
              await api.saveMeta(d, {'tried': '${DateTime.now().millisecondsSinceEpoch ~/ 1000}'});
            } else {
              final dk = '${hit.id}/${hit.tv ? d.set?.season : ''}';
              await api.saveMeta(d, details[dk] ??= await detailsFor(tmdb, hit, d));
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
    } finally {
      tmdb.close();
      _running = false;
      progress.value = null;
      queued.value = const {};
    }
    final again = _again;
    _again = null;
    if (again != null && !_stopped) await run(again);
  }

  void stop() => _stopped = true;
}
