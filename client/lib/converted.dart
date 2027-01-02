/// A Blu-ray's or HD DVD's film converted by the server to a smaller picture, for
/// connections too slow for the disc itself (server/src/convert.rs).
library;

import 'tracks.dart';

/// What the server can convert, and to which rates (Mbit/s, high to low).
class ConvertAbility {
  const ConvertAbility({this.hd = false, this.uhd = false, this.hdDvd = false, this.rates = const []});
  final bool hd;
  final bool uhd;

  /// HD DVDs too: servers before 0.1.9 can't.
  final bool hdDvd;
  final List<int> rates;

  factory ConvertAbility.fromJson(Map<String, dynamic> j) => ConvertAbility(
        hd: j['hd'] == true,
        uhd: j['uhd'] == true,
        hdDvd: j['hddvd'] == true,
        rates: [
          for (final r in (j['rates'] as List? ?? const []))
            if (r is num) r.toInt()
        ],
      );
}

/// A sound or subtitle track of the disc, by the packets that carry it.
class ConvertedTrack {
  const ConvertedTrack(this.pid, this.lang, this.codec, this.channels);
  final int pid;
  final String lang;
  final String codec;
  final int channels;
}

/// One film being converted.
class Conversion {
  const Conversion({
    required this.id,
    required this.url,
    required this.rate,
    this.chapters = const [],
    this.audio = const [],
    this.subs = const [],
    this.playingAudio,
    this.playingSub,
  });

  final String id;
  final String url;
  final int rate;
  final List<Duration> chapters;

  /// Every track of the disc's film. Only the playing ones are sent.
  final List<ConvertedTrack> audio;
  final List<ConvertedTrack> subs;
  final int? playingAudio;
  final int? playingSub;

  factory Conversion.fromJson(Map<String, dynamic> j) {
    List<ConvertedTrack> tracks(String k) => [
          for (final t in (j[k] as List? ?? const []))
            if (t is Map && t['pid'] is num)
              ConvertedTrack((t['pid'] as num).toInt(), (t['lang'] as String?) ?? '', (t['codec'] as String?) ?? '',
                  (t['channels'] as num?)?.toInt() ?? 0)
        ];
    return Conversion(
      id: j['id'] as String,
      url: j['url'] as String,
      rate: (j['rate'] as num).toInt(),
      chapters: [
        for (final c in (j['chapters'] as List? ?? const []))
          if (c is num) Duration(milliseconds: (c * 1000).round())
      ],
      audio: tracks('audio'),
      subs: tracks('subs'),
      playingAudio: (j['playing_audio'] as num?)?.toInt(),
      playingSub: (j['playing_sub'] as num?)?.toInt(),
    );
  }

  /// The tracks to choose from, named as when the disc itself plays.
  List<TrackChoice> choices(String type, {String? Function(String type, int id)? nameOf}) => buildTrackChoices(type: type, nameOf: nameOf, mpvTracks: [
        for (final t in type == 'audio' ? audio : subs)
          {'type': type, 'id': t.pid, 'src-id': t.pid, 'lang': t.lang, 'codec': t.codec, 'demux-channel-count': t.channels}
      ]);

  /// The chapter at [at], or -1.
  int chapterAt(Duration at) => chapters.lastIndexWhere((c) => c <= at);
}

/// "10 Mbit/s · 1080p". Null: the disc as it is.
String rateLabel(int? rate) => rate == null ? 'Original' : '$rate Mbit/s · ${rate >= 6 ? '1080p' : '720p'}';

/// The quality to offer on a connection that brings [bitsPerSecond]: the best
/// that leaves a third to spare, below the one playing now ([now], null: the
/// disc as it is). Null: there is none.
int? suggestRate(List<int> rates, double bitsPerSecond, {int? now}) {
  final lower = [for (final r in rates) if (now == null || r < now) r]..sort((a, b) => b - a);
  if (lower.isEmpty) return null;
  return lower.firstWhere((r) => r * 1.5e6 <= bitsPerSecond, orElse: () => lower.last);
}

/// How fast the connection is: the average over the last half minute. The film
/// comes in bursts, and nothing comes just when it stops.
class SpeedMeter {
  static const _samples = 30;
  final _last = <double>[];

  /// One second's worth.
  void add(double bitsPerSecond) {
    _last.add(bitsPerSecond);
    if (_last.length > _samples) _last.removeAt(0);
  }

  void reset() => _last.clear();

  double get average => _last.isEmpty ? 0 : _last.reduce((a, b) => a + b) / _last.length;
}

/// The playlist number in the name mpv gives a Blu-ray title: "(00800.mpls)".
int? playlistNumber(String editionTitle) {
  final m = RegExp(r'\((\d{5})\.mpls\)').firstMatch(editionTitle);
  return m == null ? null : int.parse(m[1]!);
}
