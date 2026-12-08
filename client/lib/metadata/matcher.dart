/// Matching discs to films on TMDB by their names, in the background.
library;

import 'dart:async';

import '../api.dart';
import '../settings.dart';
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
TmdbResult? bestMatch(TitleGuess guess, List<TmdbResult> results) {
  TmdbResult? best;
  var bestScore = 0.0;
  var candidates = 0;
  for (final r in results) {
    final sim = [r.title, if (r.originalTitle != null) r.originalTitle!]
        .map((t) => titleSimilarity(guess.title, t))
        .reduce((a, b) => a > b ? a : b);
    final yearOk = guess.year == null || (r.year != null && (r.year! - guess.year!).abs() <= 1);
    if (!yearOk) continue;
    // Without a year only an exact title is trusted; with one, a close title.
    final needed = guess.year == null ? 1.0 : 0.6;
    if (sim < needed) continue;
    candidates++;
    final score = sim + (r.year == guess.year ? 0.2 : 0) + (r.popularity / 1000).clamp(0, 0.1);
    if (score > bestScore) {
      bestScore = score;
      best = r;
    }
  }
  // Without a year, several films with this exact title (remakes, stage
  // recordings) can't be told apart: leave it for Identify.
  if (guess.year == null && candidates > 1) return null;
  return best;
}

/// Look one disc up and save what was found (or that nothing was).
Future<bool> matchDisc(BeamDiscApi api, Tmdb tmdb, Disc d) async {
  final guess = guessTitle(d.path, fallback: d.title);
  if (guess.title.isEmpty) return false;
  var results = await tmdb.search(guess.title, year: guess.year);
  if (results.isEmpty && guess.year != null) results = await tmdb.search(guess.title);
  final hit = bestMatch(guess, results);
  if (hit == null) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await api.saveMeta(d, {'tried': '$now'});
    return false;
  }
  // Automatic matches always use North America; other editions are chosen
  // by the user in Identify.
  await api.saveMeta(d, await tmdb.details(hit.id));
  return true;
}

/// Matches the shelf's unmatched discs one at a time while the shelf is open.
class AutoMatcher {
  AutoMatcher(this.api, {required this.onChanged});
  final BeamDiscApi api;
  final void Function(Disc) onChanged;
  bool _running = false;
  bool _stopped = false;

  /// Discs nobody has matched or edited, and not tried in the last week.
  static bool wanted(Disc d) {
    if (d.meta.known || d.meta.edited) return false;
    if (d.kind != DiscKind.dvdVideo && d.kind != DiscKind.bluray) return false;
    final tried = d.meta.tried;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return tried == null || now - tried > 7 * 24 * 3600;
  }

  Future<void> run(List<Disc> discs) async {
    if (_running || !await MetadataPrefs.autoMatch()) return;
    final todo = discs.where(wanted).toList();
    if (todo.isEmpty) return;
    final tmdb = await tmdbClient();
    if (tmdb == null) return;
    _running = true;
    try {
      for (final d in todo) {
        if (_stopped) break;
        try {
          await matchDisc(api, tmdb, d);
          onChanged(d);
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
    }
  }

  void stop() => _stopped = true;
}
