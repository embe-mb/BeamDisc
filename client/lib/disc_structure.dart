/// What a disc holds, as the server reads it from the disc's own tables
/// (GET /api/v1/discs/{id}/structure): its titles (DVD) or playlists
/// (Blu-ray), their lengths, and whether each is the main programme, an
/// extra, a short clip, a menu loop, or a game or gallery worked with buttons.
///
/// The player uses it to tell the programme (show the playback controls)
/// from what a disc plays around it: warnings, logos, trailers before the
/// menu, and the menus themselves.
library;

import 'disc_names.dart';
import 'tracks.dart';

enum TitleClass { main, extra, clip, loop, interactive }

class DiscTitle {
  DiscTitle(this.n, this.seconds, this.cls, {this.audio = const [], this.subs = const [], this.aspect, this.standard = '', this.captions = false, this.letterbox = false, this.chapterNames = const [], this.pip = false, this.stereo = false, this.sameAs = const [], this.chapters = 0});

  /// DVD: title number (1-based). Blu-ray: playlist number (00800.mpls = 800).
  final int n;
  final double seconds;
  final TitleClass cls;

  /// The audio and subtitle streams the title declares, in the disc's order.
  final List<DiscTrack> audio;
  final List<DiscTrack> subs;

  /// DVD: the picture shape the title declares, "4:3" or "16:9" (null when
  /// unknown, or on a Blu-ray). It wins over the video stream's own flag,
  /// which some discs get wrong for a whole film.
  final String? aspect;

  /// DVD: "NTSC" or "PAL" (empty: not known).
  final String standard;

  /// DVD: closed captions are declared inside the video.
  final bool captions;

  /// DVD: a widescreen film inside a 4:3 picture, as the disc declares.
  final bool letterbox;

  /// DVD: the chapters' names, first chapter first, on the few discs whose
  /// own text gives them. Empty strings, and chapters past the end, have none.
  final List<String> chapterNames;

  /// How many chapters it has (0: not known).
  final int chapters;

  /// Blu-ray: a small second picture can be shown over it.
  final bool pip;

  /// Blu-ray: other playlists that play exactly the same.
  final List<int> sameAs;

  /// Blu-ray: it's in 3D.
  final bool stereo;

  static List<DiscTrack> _tracks(Object? v) => [
        for (final t in (v as List? ?? const []))
          if (t is Map) DiscTrack.fromJson(t.cast<String, dynamic>()),
      ];

  factory DiscTitle.fromJson(Map<String, dynamic> j) => DiscTitle(
        (j['n'] as num?)?.toInt() ?? 0,
        (j['seconds'] as num?)?.toDouble() ?? 0,
        switch (j['class']) {
          'main' => TitleClass.main,
          'extra' => TitleClass.extra,
          'loop' => TitleClass.loop,
          'interactive' => TitleClass.interactive,
          _ => TitleClass.clip,
        },
        audio: _tracks(j['audio']),
        subs: _tracks(j['subs']),
        standard: (j['standard'] as String?) ?? '',
        captions: j['captions'] == true,
        letterbox: j['letterbox'] == true,
        chapters: (j['chapters'] as num?)?.toInt() ?? 0,
        pip: j['pip'] == true,
        stereo: j['stereo'] == true,
        sameAs: [for (final n in (j['same_as'] as List? ?? const [])) if (n is num) n.toInt()],
        chapterNames: [for (final n in (j['chapter_names'] as List? ?? const [])) n is String ? n : ''],
        aspect: switch (j['aspect']) { '4:3' => '4:3', '16:9' => '16:9', _ => null },
      );
}

class DiscStructure {
  DiscStructure(this.isBluray, this.titles, {this.hasMenu = true, this.film, this.skippable, this.regions = const [],
      this.disc = '', this.lines = '', this.hdr = '', this.bytes = 0, this.report = const [], this.javaMenus = false, this.numberMenus = false, this.name = '', this.set, this.fileSizes = const [], this.names});

  final bool isBluray;
  final List<DiscTitle> titles;

  /// Whether the disc has a menu to pick from. Some only play their film.
  /// An older server doesn't say: then it's taken to have one.
  final bool hasMenu;

  /// The number of the title the disc's own "play" leads to, as the server
  /// worked out from the disc's commands (null: an older server, or none).
  final int? film;

  /// Whether anything the disc plays before its menu can be skipped. False:
  /// nothing plays there, or the disc forbids skipping all of it. Null: not
  /// known (a Blu-ray, or an older server).
  final bool? skippable;

  /// Blu-ray: any of its titles or menus is a Java program (BD-J).
  final bool javaMenus;

  /// Video CD: it has menus worked with numbers (Playback Control).
  final bool numberMenus;

  /// DVD: the regions it plays in. Empty: all, or not known.
  final List<int> regions;

  /// The disc its files would need, "DVD-9" or "BD-50" (empty: an older
  /// server), and how many bytes they are.
  final String disc;
  final int bytes;

  /// The film's picture: "480i", "1080p", "2160p"; and "HDR10",
  /// "Dolby Vision" or empty.
  final String lines;
  final String hdr;

  /// A technical report on the film: parts ("Video", "Audio #1"), each a
  /// list of names and values.
  final List<(String, List<(String, String)>)> report;

  /// Blu-ray: the disc's own name for itself (empty: none given), and which
  /// disc of how many it says it is.
  final String name;
  final (int, int)? set;

  /// The sizes of the files a disc database knows it by, in order: a DVD's
  /// VIDEO_TS, a Blu-ray's clips. Empty: not all known.
  final List<int> fileSizes;

  /// The names its extras and tracks were given (null: an older server,
  /// which can't keep any).
  DiscNames? names;

  /// The title or playlist with this number, or the one it's a copy of.
  DiscTitle? titleOf(int n) =>
      titles.where((t) => t.n == n).firstOrNull ?? titles.where((t) => t.sameAs.contains(n)).firstOrNull;

  static List<int> _sizes(Map<String, dynamic> j) {
    final l = switch (j['kind']) {
      'bluray' => j['clips'],
      // (The server lists 200 at most.)
      'dvd' => switch (j['files']) { final List f when f.length < 200 => [for (final x in f) x is Map ? x['size'] : null], _ => null },
      _ => null,
    };
    return l is List && l.every((n) => n is int) ? l.cast<int>() : const [];
  }

  static List<(String, List<(String, String)>)> _report(Object? v) => [
        for (final p in (v is List ? v : const []))
          if (p is List && p.length == 2 && p[1] is List)
            ('${p[0]}', [for (final l in p[1] as List) if (l is List && l.length == 2) ('${l[0]}', '${l[1]}')]),
      ];

  factory DiscStructure.fromJson(Map<String, dynamic> j) => DiscStructure(
        j['kind'] == 'bluray',
        [
          for (final t in (j['titles'] as List? ?? const []))
            if (t is Map) DiscTitle.fromJson(t.cast<String, dynamic>()),
        ],
        hasMenu: j['menu'] != false,
        film: (j['main_title'] as num?)?.toInt(),
        skippable: j['skippable'] as bool?,
        regions: [for (final r in (j['regions'] as List? ?? const [])) if (r is num) r.toInt()],
        disc: (j['disc'] as String?) ?? '',
        lines: (j['lines'] as String?) ?? '',
        hdr: (j['hdr'] as String?) ?? '',
        bytes: [for (final f in (j['files'] as List? ?? const [])) if (f is Map && f['size'] is num) (f['size'] as num).toInt()].fold(0, (a, b) => a + b),
        report: _report(j['report']),
        javaMenus: [j['first_play'], j['top_menu'], ...(j['bd_titles'] as List? ?? const [])].contains('bdj'),
        numberMenus: j['top_menu'] == 'pbc',
        fileSizes: _sizes(j),
        names: DiscNames.fromJson(j['names']),
        name: j['name'] is String ? j['name'] as String : '',
        set: switch (j['set']) { [final int n, final int of] => (n, of), _ => null },
      );

  /// The class of what's playing.
  ///  - DVD: mpv's current-edition is the title number minus one, exactly.
  ///  - Blu-ray: mpv numbers playlists its own way, so match on length
  ///    (playlists the server merged as copies share a length anyway).
  /// Falls back on the length alone when there's no match.
  TitleClass classify({required int edition, required double seconds}) {
    if (!isBluray && edition >= 0) {
      for (final t in titles) {
        if (t.n == edition + 1) return t.cls;
      }
    }
    if (isBluray && seconds > 0) {
      DiscTitle? best;
      for (final t in titles) {
        final d = (t.seconds - seconds).abs();
        if (d <= 1.5 && (best == null || d < (best.seconds - seconds).abs())) best = t;
      }
      if (best != null) return best.cls;
    }
    return byLength(seconds);
  }

  /// The film: the title the disc itself plays as its film, else the longest
  /// title classed as the main programme (or the longest at all, if none is).
  DiscTitle? get mainTitle {
    final led = film == null ? null : titles.where((t) => t.n == film).firstOrNull;
    if (led != null) return led;
    final mains = titles.where((t) => t.cls == TitleClass.main).toList();
    final pool = mains.isNotEmpty ? mains : titles.where((t) => t.cls != TitleClass.loop && t.cls != TitleClass.interactive).toList();
    if (pool.isEmpty) return null;
    return pool.reduce((a, b) => b.seconds > a.seconds ? b : a);
  }

  /// The DVD title mpv is playing (current-edition is its number minus
  /// one), or null: a Blu-ray, a menu, or not known.
  DiscTitle? dvdTitle(int edition) {
    if (isBluray || edition < 0) return null;
    return titles.where((t) => t.n == edition + 1).firstOrNull;
  }

  /// The DVD titles that are games, galleries or menus, as mpv's
  /// dvd-button-titles takes them ("3,7"): it handles their buttons like a
  /// menu's. Empty when there are none.
  String get buttonTitles =>
      isBluray ? '' : [for (final t in titles) if (t.cls == TitleClass.interactive) t.n].join(',');

  /// Without the disc's tables: the same thresholds the server uses.
  static TitleClass byLength(double seconds) {
    if (seconds < 60) return TitleClass.clip;
    if (seconds >= 20 * 60) return TitleClass.main;
    return TitleClass.extra;
  }
}

/// Should the player show its playback controls?
///
/// Only for the programme: the main feature at any time (also on a disc that
/// starts it with no menu), and extras once the disc has shown its menu, so
/// the user picked them (trailers a disc plays before its menu are extras
/// too, and stay bare). A disc with no menu ([hasMenu] false) never shows
/// one, so there its extras count at once. Never on a menu, a short clip, a
/// menu loop, or a game: seeking in one would break it.
bool isProgramme({
  required bool menuActive,
  required bool menuSeen,
  required TitleClass? playing,
  bool hasMenu = true,
}) {
  if (menuActive || playing == null) return false;
  return switch (playing) {
    TitleClass.main => true,
    TitleClass.extra => menuSeen || !hasMenu,
    TitleClass.clip || TitleClass.loop || TitleClass.interactive => false,
  };
}

/// mpv's video-crop for the 16:9 middle of a 4:3 picture stored as [w]x[h].
String zoomCrop(int w, int h) {
  final rows = (h * 3 ~/ 4) & ~1;
  return '${w}x$rows+0+${((h - rows) ~/ 2) & ~1}';
}
