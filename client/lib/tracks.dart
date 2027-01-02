/// The audio and subtitle choices the player offers, named the way the disc
/// declares them.
///
/// mpv lists every stream it meets, named from whatever program chain was
/// playing when it first saw it (often the menu's), so the same film showed
/// "Track 1, Track 2, EN, Track 3, JA". A 16:9 DVD also keeps each subtitle
/// language in several copies (widescreen, letterbox), and the MPEG-2 video
/// carries closed captions as one more "subtitle".
///
/// So the list comes from the title's
/// own IFO table (read by the server): one entry per stream the title
/// declares, in its order, matched to the mpv track that carries it. Names
/// are languages: "English", or "English 1", "English 2" when a language
/// appears more than once, with what a track is for ("Commentary",
/// "Captions") and, for audio, its speakers ("Dolby Digital 5.1"). Closed
/// captions only when asked for.
library;

/// One audio or subtitle stream as the disc's IFO declares it.
class DiscTrack {
  const DiscTrack({
    required this.lang,
    this.note = '',
    this.ids = const [],
    this.codec = '',
    this.name = '',
    this.layout = '',
    this.surround = false,
    this.karaoke = false,
    this.pid,
  });

  /// ISO 639 code as on the disc ("en", or "eng" on Blu-ray), or empty.
  final String lang;

  /// "commentary", "forced", "visually impaired"... or empty.
  final String note;

  /// MPEG-PS stream ids (mpv's "src-id") that may carry it, best first.
  final List<int> ids;

  /// "ac3", "dts", "lpcm"...
  final String codec;

  /// Audio: its format's full name as the sound itself says, "DTS-HD Master
  /// Audio". Only for the film; else empty.
  final String name;

  /// Audio: speakers, "5.1", "2.0", "1.0", or empty when not known.
  final String layout;

  /// Audio: two channels that carry Dolby Surround.
  final bool surround;
  final bool karaoke;

  /// Blu-ray: mpv's "src-id" for it (null: an older server).
  final int? pid;

  /// The number it goes by among the title's tracks of its kind.
  int? get id => pid ?? ids.firstOrNull;

  /// Audio: "Dolby Digital 5.1", "DTS 5.1", "PCM 2.0 Stereo".
  String get sound => name.startsWith('DTS') || name.startsWith('Dolby TrueHD') || name == 'Dolby Digital Plus'
      ? '$name $layout'.trim()
      : soundName(codec, layout, surround: surround);

  factory DiscTrack.fromJson(Map<String, dynamic> j) => DiscTrack(
        lang: (j['lang'] as String?) ?? '',
        note: (j['note'] as String?) ?? '',
        ids: [
          for (final i in (j['ids'] as List? ?? const []))
            if (i is num) i.toInt()
        ],
        codec: (j['codec'] as String?) ?? '',
        name: (j['name'] as String?) ?? '',
        layout: (j['layout'] as String?) ?? '',
        surround: j['surround'] == true,
        karaoke: j['karaoke'] == true,
        pid: (j['pid'] as num?)?.toInt(),
      );
}

/// Something to pick in a track menu: mpv's track id ("no" for off) and
/// the name to show.
class TrackChoice {
  const TrackChoice(this.id, this.label, [this.detail = '', this.codec = '', this.lang = '']);
  final String id;
  final String label;

  /// Audio: its format and speakers, "Dolby Digital 5.1", or empty.
  final String detail;

  /// Subtitles: mpv's name for what they're made of.
  final String codec;

  /// Subtitles: the language's code, or empty.
  final String lang;

  @override
  bool operator ==(Object other) => other is TrackChoice && other.id == id && other.label == label;
  @override
  int get hashCode => Object.hash(id, label);
  @override
  String toString() => '$label ($id)';
}

/// Where always shown subtitles come from: mpv's id of the track, and whether
/// all of it is meant ([whole]) or only what it marks as forced.
typedef ForcedSubtitles = ({String id, bool whole});

/// The track to take a disc's always shown subtitles from while subtitles are
/// off: one in the language of the sound that plays, else (on a
/// Blu-ray) the one chosen now. Null: none fits.
///
/// A DVD can have a track with nothing else, where they aren't marked. [audio] and [subs] are what its
/// title declares: mpv doesn't know every DVD track's language.
ForcedSubtitles? forcedSubtitlesFrom(List<Map<String, dynamic>> mpvTracks, {List<DiscTrack>? audio, List<DiscTrack>? subs}) {
  Map<String, dynamic>? playing(String type) =>
      mpvTracks.where((t) => t['type'] == type && t['selected'] == true).firstOrNull;
  final sound = playing('audio');
  if (subs != null) {
    final lang = audio?.where((d) => d.ids.contains(sound == null ? null : _srcId(sound))).firstOrNull?.lang ?? sound?['lang'];
    if (lang == null || lang == '') return null;
    final mine = subs.where((d) => d.lang == lang).toList();
    final from = mine.where((d) => d.note == 'forced').firstOrNull ?? mine.where((d) => d.note.isEmpty).firstOrNull;
    for (final id in from?.ids ?? const <int>[]) {
      final t = mpvTracks.where((t) => t['type'] == 'sub' && t['codec'] == 'dvd_subtitle' && _srcId(t) == id).firstOrNull;
      if (t != null) return (id: _id(t), whole: from!.note == 'forced');
    }
    return null;
  }
  final shown = mpvTracks.where((t) => t['type'] == 'sub' && t['codec'] == 'hdmv_pgs_subtitle');
  final lang = sound?['lang'];
  final own = lang == null ? null : shown.where((t) => t['lang'] == lang).firstOrNull;
  final now = playing('sub');
  final t = own ?? (now != null && shown.contains(now) ? now : null);
  return t == null ? null : (id: _id(t), whole: false);
}

/// The tracks to begin with where the disc doesn't choose: sound in
/// [language] (a two-letter code), else the disc's first; and the subtitles
/// that belong to it whatever the viewer picked, if there are any. By their
/// numbers.
({int? audio, int? sub}) startingTracks(List<DiscTrack> audio, List<DiscTrack> subs, String language) {
  final a = audio.where((t) => t.lang == language && t.note.isEmpty).firstOrNull ?? audio.firstOrNull;
  final s = a == null || a.lang.isEmpty ? null : subs.where((t) => t.note == 'forced' && t.lang == a.lang).firstOrNull;
  return (audio: a?.id, sub: s?.id);
}

/// mpv's codec name for the closed captions in MPEG-2 video.
const _ccCodec = 'eia_608';

/// Builds the choices for one kind of track.
///
/// [type] is mpv's track type, "audio" or "sub". [mpvTracks] is mpv's
/// track-list. [declared] is what the playing title's IFO declares (null: not
/// known, e.g. a Blu-ray or a menu, and mpv's own list is used). Declared but
/// empty means the title has none: what mpv still lists then is left over
/// from the disc's menu, whose highlights are a subtitle stream.
/// Subtitles don't include "Off": the caller adds it. [nameOf]: the names
/// given to tracks (disc_names.dart), by their number.
List<TrackChoice> buildTrackChoices({
  required String type,
  required List<Map<String, dynamic>> mpvTracks,
  List<DiscTrack>? declared,
  bool showClosedCaptions = false,
  String? Function(String type, int id)? nameOf,
}) {
  final ofType = [
    for (final t in mpvTracks)
      if (t['type'] == type) t
  ];
  final entries = <({String id, String lang, String note, String sound, String codec, String? name})>[];

  final usable = declared != null && (declared.isEmpty || declared.any((d) => d.ids.isNotEmpty));
  if (usable) {
    final used = <String>{};
    for (final d in declared) {
      for (final src in d.ids) {
        final m = ofType.where((t) => _srcId(t) == src && t['codec'] != _ccCodec && !used.contains(_id(t))).firstOrNull;
        if (m != null) {
          used.add(_id(m));
          final note = d.karaoke && d.note.isEmpty ? 'karaoke' : d.note;
          entries.add((id: _id(m), lang: d.lang, note: note, sound: type == 'audio' ? d.sound : '', codec: _codec(m), name: nameOf?.call(type, d.ids.first)));
          break;
        }
      }
    }
    // A Super Video CD doesn't declare its subtitles: the server may have missed one.
    for (final t in ofType.where((t) => t['codec'] == 'svcd_subtitle' && !used.contains(_id(t)))) {
      entries.add((id: _id(t), lang: '', note: '', sound: '', codec: _codec(t), name: nameOf?.call(type, _srcId(t) ?? 0)));
    }
  } else {
    for (final t in ofType) {
      if (t['codec'] == _ccCodec || _isPipSound(t)) continue;
      final channels = (t['demux-channel-count'] as num?)?.toInt() ?? 0;
      entries.add((
        id: _id(t),
        lang: (t['lang'] as String?) ?? '',
        note: '',
        sound: type == 'audio' ? soundName((t['codec'] as String?) ?? '', _layoutOf(channels)) : '',
        codec: _codec(t),
        name: switch (_srcId(t)) { final id? => nameOf?.call(type, id), _ => null },
      ));
    }
  }

  final labels = trackLabels([for (final e in entries) (lang: e.lang, note: e.note, name: e.name)], type);
  final out = <TrackChoice>[];
  for (var i = 0; i < entries.length; i++) {
    out.add(TrackChoice(entries[i].id, labels[i], entries[i].sound, type == 'sub' ? entries[i].codec : '', entries[i].lang));
  }

  if (type == 'sub' && showClosedCaptions) {
    final cc = [
      for (final t in ofType)
        if (t['codec'] == _ccCodec) t
    ];
    for (var i = 0; i < cc.length; i++) {
      out.add(TrackChoice(_id(cc[i]), cc.length > 1 ? 'Closed captions ${i + 1}' : 'Closed captions', '', _ccCodec));
    }
  }
  return out;
}

/// What to call each of a title's tracks of one kind: "English", "English
/// (Commentary)", or with a name it was given, "English (Interview with the
/// crew)". Numbered only where language and purpose are both the same.
List<String> trackLabels(List<({String lang, String note, String? name})> tracks, String type) {
  final parts = [
    for (final t in tracks)
      switch (t.lang.trim().isEmpty ? '' : languageName(t.lang)) {
        // The name says it all.
        final l when t.name != null && (l.isEmpty || t.name!.toLowerCase().contains(l.toLowerCase())) => (t.name!, null),
        final l => (l.isEmpty ? (type == 'audio' ? 'Audio' : 'Subtitles') : l, t.name ?? noteLabel(t.note)),
      }
  ];
  final total = <Object, int>{};
  for (final p in parts) {
    total[p] = (total[p] ?? 0) + 1;
  }
  final seen = <Object, int>{};
  return [
    for (final p in parts)
      () {
        final n = seen[p] = (seen[p] ?? 0) + 1;
        final number = total[p]! > 1 ? ' $n' : '';
        return p.$2 == null ? '${p.$1}$number' : '${p.$1} (${p.$2}$number)';
      }()
  ];
}

/// Whether [t], of mpv's track-list, is closed captions.
bool isClosedCaptions(Map<String, dynamic> t) => t['codec'] == _ccCodec;

String _codec(Map<String, dynamic> t) => (t['codec'] as String?) ?? '';
String _id(Map<String, dynamic> t) => '${t['id']}';
int? _srcId(Map<String, dynamic> t) => (t['src-id'] as num?)?.toInt();

/// The sound of a Blu-ray's picture-in-picture video. It's heard together
/// with the film's, not in its place.
bool _isPipSound(Map<String, dynamic> t) => t['type'] == 'audio' && ((_srcId(t) ?? 0) & ~0x1f) == 0x1a00;

/// What a track is for, as the disc marks it. Null for an ordinary one.
String? noteLabel(String note) => switch (note) {
      '' => null,
      'visually impaired' => 'Audio description',
      _ => note[0].toUpperCase() + note.substring(1),
    };

/// Speakers for a channel count alone (mpv's, on a Blu-ray).
String _layoutOf(int channels) => switch (channels) {
      1 || 2 || 3 || 4 || 5 => '$channels.0',
      6 => '5.1',
      7 => '6.1',
      8 => '7.1',
      _ => '',
    };

/// A sound format as disc cases print it: "Dolby Digital 5.1", "PCM 2.0
/// Stereo". Empty when nothing is known.
String soundName(String codec, String layout, {bool surround = false}) {
  final format = switch (codec) {
    'ac3' => 'Dolby Digital',
    'eac3' => 'Dolby Digital Plus',
    'truehd' => 'Dolby TrueHD',
    'dts' => 'DTS',
    'lpcm' || 'pcm_dvd' || 'pcm_bluray' => 'PCM',
    'mpeg' || 'mp2' || 'mp1' => 'MPEG',
    _ => '',
  };
  final speakers = switch (layout) {
    '1.0' => '1.0 Mono',
    '2.0' => surround ? '2.0 Surround' : '2.0 Stereo',
    _ => layout,
  };
  return [format, speakers].where((s) => s.isNotEmpty).join(' ');
}

/// "en" / "eng" -> "English". Unknown codes are shown as they are, upper
/// case; no code at all is "Unknown".
String languageName(String code) {
  final c = code.trim().toLowerCase();
  if (c.isEmpty) return 'Unknown';
  return _languages[c] ?? c.toUpperCase();
}

const _languages = {
  'en': 'English',
  'eng': 'English',
  'ja': 'Japanese',
  'jpn': 'Japanese',
  'fr': 'French',
  'fra': 'French',
  'fre': 'French',
  'es': 'Spanish',
  'spa': 'Spanish',
  'de': 'German',
  'deu': 'German',
  'ger': 'German',
  'it': 'Italian',
  'ita': 'Italian',
  'pt': 'Portuguese',
  'por': 'Portuguese',
  'nl': 'Dutch',
  'nld': 'Dutch',
  'dut': 'Dutch',
  'sv': 'Swedish',
  'swe': 'Swedish',
  'no': 'Norwegian',
  'nor': 'Norwegian',
  'nb': 'Norwegian',
  'nob': 'Norwegian',
  'da': 'Danish',
  'dan': 'Danish',
  'fi': 'Finnish',
  'fin': 'Finnish',
  'is': 'Icelandic',
  'isl': 'Icelandic',
  'ice': 'Icelandic',
  'pl': 'Polish',
  'pol': 'Polish',
  'cs': 'Czech',
  'ces': 'Czech',
  'cze': 'Czech',
  'sk': 'Slovak',
  'slk': 'Slovak',
  'slo': 'Slovak',
  'hu': 'Hungarian',
  'hun': 'Hungarian',
  'ro': 'Romanian',
  'ron': 'Romanian',
  'rum': 'Romanian',
  'bg': 'Bulgarian',
  'bul': 'Bulgarian',
  'el': 'Greek',
  'ell': 'Greek',
  'gre': 'Greek',
  'tr': 'Turkish',
  'tur': 'Turkish',
  'ru': 'Russian',
  'rus': 'Russian',
  'uk': 'Ukrainian',
  'ukr': 'Ukrainian',
  'hr': 'Croatian',
  'hrv': 'Croatian',
  'sr': 'Serbian',
  'srp': 'Serbian',
  'sl': 'Slovenian',
  'slv': 'Slovenian',
  'et': 'Estonian',
  'est': 'Estonian',
  'lv': 'Latvian',
  'lav': 'Latvian',
  'lt': 'Lithuanian',
  'lit': 'Lithuanian',
  'he': 'Hebrew',
  'heb': 'Hebrew',
  'iw': 'Hebrew',
  'ar': 'Arabic',
  'ara': 'Arabic',
  'fa': 'Persian',
  'fas': 'Persian',
  'per': 'Persian',
  'hi': 'Hindi',
  'hin': 'Hindi',
  'th': 'Thai',
  'tha': 'Thai',
  'vi': 'Vietnamese',
  'vie': 'Vietnamese',
  'id': 'Indonesian',
  'ind': 'Indonesian',
  'in': 'Indonesian',
  'ms': 'Malay',
  'msa': 'Malay',
  'may': 'Malay',
  'tl': 'Tagalog',
  'tgl': 'Tagalog',
  'fil': 'Filipino',
  'zh': 'Chinese',
  'zho': 'Chinese',
  'chi': 'Chinese',
  'ko': 'Korean',
  'kor': 'Korean',
  'ca': 'Catalan',
  'cat': 'Catalan',
  'eu': 'Basque',
  'eus': 'Basque',
  'baq': 'Basque',
  'gl': 'Galician',
  'glg': 'Galician',
  'ga': 'Irish',
  'gle': 'Irish',
  'cy': 'Welsh',
  'cym': 'Welsh',
  'wel': 'Welsh',
  'la': 'Latin',
  'lat': 'Latin',
};
