/// What a disc holds, as the server reads it from the disc's own tables
/// (GET /api/v1/discs/{id}/structure): its titles (DVD) or playlists
/// (Blu-ray), their lengths, and whether each is the main programme, an
/// extra, a short clip, a menu loop, or a game or gallery worked with buttons.
///
/// The player uses it to tell the programme (show the playback controls)
/// from what a disc plays around it: warnings, logos, trailers before the
/// menu, and the menus themselves.
library;

import 'tracks.dart';

enum TitleClass { main, extra, clip, loop, interactive }

class DiscTitle {
  DiscTitle(this.n, this.seconds, this.cls, {this.audio = const [], this.subs = const [], this.aspect});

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
        aspect: switch (j['aspect']) { '4:3' => '4:3', '16:9' => '16:9', _ => null },
      );
}

class DiscStructure {
  DiscStructure(this.isBluray, this.titles);

  final bool isBluray;
  final List<DiscTitle> titles;

  factory DiscStructure.fromJson(Map<String, dynamic> j) => DiscStructure(
        j['kind'] == 'bluray',
        [
          for (final t in (j['titles'] as List? ?? const []))
            if (t is Map) DiscTitle.fromJson(t.cast<String, dynamic>()),
        ],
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

  /// The film: the longest title classed as the main programme (or the
  /// longest title at all, if none is).
  DiscTitle? get mainTitle {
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
/// too, and stay bare). Never on a menu, a short clip, a menu loop, or a game:
/// seeking in one would break it.
bool isProgramme({
  required bool menuActive,
  required bool menuSeen,
  required TitleClass? playing,
}) {
  if (menuActive || playing == null) return false;
  return switch (playing) {
    TitleClass.main => true,
    TitleClass.extra => menuSeen,
    TitleClass.clip || TitleClass.loop || TitleClass.interactive => false,
  };
}
