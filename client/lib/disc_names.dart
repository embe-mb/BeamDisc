/// Names for what a disc doesn't name itself: its extras and episodes, and
/// what each of its audio and subtitle tracks is for. The user's own, and
/// those found on TheDiscDB (metadata/disc_db.dart); the user's win. The
/// server keeps them (server/src/names.rs).
library;

import 'disc_structure.dart';
import 'tracks.dart';

class DiscNames {
  const DiscNames({this.own = const {}, this.found = const {}, this.lookedUp, this.listed = false});

  /// By what they belong to: "t3", "a3.128", "s3.32", "c3.5" ([titleKey],
  /// [trackKey], [chapterKey]).
  final Map<String, String> own;
  final Map<String, String> found;

  /// When the disc was last looked up (null: never), and whether TheDiscDB
  /// had it.
  final DateTime? lookedUp;
  final bool listed;

  String? operator [](String? key) => key == null ? null : own[key] ?? found[key];

  static String titleKey(DiscTitle t) => 't${t.n}';

  /// [type] is mpv's, "audio" or "sub". Null when the track has no number.
  static String? trackKey(DiscTitle t, String type, int? id) => id == null ? null : '${type == 'audio' ? 'a' : 's'}${t.n}.$id';

  /// [chapter] counts from 1.
  static String chapterKey(DiscTitle t, int chapter) => 'c${t.n}.$chapter';
  static bool isChapter(String key) => key.startsWith('c');

  static DiscNames? fromJson(Object? v) {
    if (v is! Map) return null;
    Map<String, String> names(Object? m) => {
          if (m is Map)
            for (final e in m.entries)
              if (e.value is String) '${e.key}': e.value as String
        };
    final at = (v['looked_up'] as num?)?.toInt() ?? 0;
    return DiscNames(
      own: names(v['own']),
      found: names(v['found']),
      lookedUp: at > 0 ? DateTime.fromMillisecondsSinceEpoch(at * 1000) : null,
      listed: v['listed'] == true,
    );
  }
}

/// A name the server will take: one line, not too long. Empty: none.
String cleanName(String v) {
  final s = v.replaceAll(RegExp('[\\x00-\\x1f\\x7f-\\x9f\\u2028\\u2029\\u202a-\\u202e\\u2066-\\u2069]+'), ' ').trim();
  final r = s.runes;
  return r.length <= 200 ? s : String.fromCharCodes(r.take(200)).trim();
}

/// Text subtitles, which are numbered by their place in a playlist's list
/// (mpv's src-id), not by where they are in the video.
const firstTextSubtitle = 0x18000;

/// How the tracks of a playing title are named: by mpv's src-id.
/// [playlist]: a Blu-ray's; one that's a copy of [t] with its tracks in
/// another order has the same ones by the same numbers.
String? Function(String type, int id)? trackNames(DiscNames? names, DiscTitle? t, {int? playlist}) {
  if (names == null || t == null || names.own.isEmpty && names.found.isEmpty) return null;
  final copy = playlist != null && playlist != t.n;
  return (type, id) => copy && id >= firstTextSubtitle ? null : names[DiscNames.trackKey(t, type, id)];
}

/// The names of [t]'s chapters, first chapter first; empty where there's none.
/// What the disc's own text says goes before what was found.
List<String> chapterNames(DiscNames? names, DiscTitle? t) {
  if (t == null) return const [];
  final own = t.chapterNames;
  if (names == null || t.chapters == 0) return own;
  final all = [
    for (var i = 0; i < t.chapters; i++)
      names.own[DiscNames.chapterKey(t, i + 1)] ??
          (i < own.length && own[i].isNotEmpty ? own[i] : names.found[DiscNames.chapterKey(t, i + 1)] ?? '')
  ];
  return all.every((n) => n.isEmpty) ? const [] : all;
}

/// [tracks] as the player's menus would call them without any names.
List<String> plainLabels(List<DiscTrack> tracks, String type) =>
    trackLabels([for (final t in tracks) (lang: t.lang, note: t.karaoke && t.note.isEmpty ? 'karaoke' : t.note, name: null)], type);
