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
/// appears more than once. Closed captions only when asked for.
library;

/// One audio or subtitle stream as the disc's IFO declares it.
class DiscTrack {
  const DiscTrack({required this.lang, this.note = '', this.ids = const []});

  /// ISO 639 code as on the disc ("en", or "eng" on Blu-ray), or empty.
  final String lang;

  /// "commentary", "forced", "visually impaired"... or empty.
  final String note;

  /// MPEG-PS stream ids (mpv's "src-id") that may carry it, best first.
  final List<int> ids;

  factory DiscTrack.fromJson(Map<String, dynamic> j) => DiscTrack(
        lang: (j['lang'] as String?) ?? '',
        note: (j['note'] as String?) ?? '',
        ids: [
          for (final i in (j['ids'] as List? ?? const []))
            if (i is num) i.toInt()
        ],
      );
}

/// Something to pick in a track menu: mpv's track id ("no" for off) and
/// the name to show.
class TrackChoice {
  const TrackChoice(this.id, this.label);
  final String id;
  final String label;

  @override
  bool operator ==(Object other) => other is TrackChoice && other.id == id && other.label == label;
  @override
  int get hashCode => Object.hash(id, label);
  @override
  String toString() => '$label ($id)';
}

/// mpv's codec name for the closed captions in MPEG-2 video.
const _ccCodec = 'eia_608';

/// Builds the choices for one kind of track.
///
/// [type] is mpv's track type, "audio" or "sub". [mpvTracks] is mpv's
/// track-list. [declared] is what the playing title's IFO declares (null or
/// empty: not known, e.g. a Blu-ray or a menu, and mpv's own list is used).
/// Subtitles don't include "Off": the caller adds it.
List<TrackChoice> buildTrackChoices({
  required String type,
  required List<Map<String, dynamic>> mpvTracks,
  List<DiscTrack>? declared,
  bool showClosedCaptions = false,
}) {
  final ofType = [
    for (final t in mpvTracks)
      if (t['type'] == type) t
  ];
  final entries = <({String id, String lang, String note})>[];

  final usable = declared != null && declared.any((d) => d.ids.isNotEmpty);
  if (usable) {
    final used = <String>{};
    for (final d in declared) {
      for (final src in d.ids) {
        final m = ofType.where((t) => _srcId(t) == src && t['codec'] != _ccCodec && !used.contains(_id(t))).firstOrNull;
        if (m != null) {
          used.add(_id(m));
          entries.add((id: _id(m), lang: d.lang, note: d.note));
          break;
        }
      }
    }
  } else {
    for (final t in ofType) {
      if (t['codec'] == _ccCodec) continue;
      entries.add((id: _id(t), lang: (t['lang'] as String?) ?? '', note: ''));
    }
  }

  final names = [for (final e in entries) languageName(e.lang)];
  final total = <String, int>{};
  for (final n in names) {
    total[n] = (total[n] ?? 0) + 1;
  }
  final seen = <String, int>{};
  final out = <TrackChoice>[];
  for (var i = 0; i < entries.length; i++) {
    final n = names[i];
    seen[n] = (seen[n] ?? 0) + 1;
    var label = total[n]! > 1 ? '$n ${seen[n]}' : n;
    final note = _noteLabel(entries[i].note);
    if (note != null) label += ' ($note)';
    out.add(TrackChoice(entries[i].id, label));
  }

  if (type == 'sub' && showClosedCaptions) {
    final cc = [
      for (final t in ofType)
        if (t['codec'] == _ccCodec) t
    ];
    for (var i = 0; i < cc.length; i++) {
      out.add(TrackChoice(_id(cc[i]), cc.length > 1 ? 'Closed captions ${i + 1}' : 'Closed captions'));
    }
  }
  return out;
}

String _id(Map<String, dynamic> t) => '${t['id']}';
int? _srcId(Map<String, dynamic> t) => (t['src-id'] as num?)?.toInt();

/// Only the notes that help pick: the rest stay out of the name.
String? _noteLabel(String note) => switch (note) {
      'commentary' => 'Commentary',
      'forced' => 'Forced',
      'visually impaired' => 'Audio description',
      _ => null,
    };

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
