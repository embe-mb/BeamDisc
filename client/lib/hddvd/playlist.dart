/// An HD DVD's playlist: its titles, what each plays, and which
/// applications run over them.
library;

import 'dom.dart';
import 'timing.dart';

class HdSegment {
  HdSegment(this.src, this.begin, this.end, this.order, this.autorun, this.language);
  final String src;
  final double begin, end;
  final int order;
  final bool autorun;
  final String language;
}

class HdTrack {
  HdTrack(this.number, this.language, this.selectable, this.forced);
  final int number;
  final String language;
  final bool selectable, forced;
}

class HdTitle {
  HdTitle(this.node, this.number);
  final HdNode node;
  final int number;
  String get id => node.id ?? '';
  String get onEnd => node.attrs['onEnd'] ?? '';
  String get displayName => node.attrs['displayName'] ?? '';

  /// In the playlist's own seconds, which are 1.001 long.
  double seconds = 0;
  bool hasVideo = false;
  final List<HdSegment> segments = [];
  final List<(String, double)> events = [];
  final List<double> pauses = [];
  final List<double> chapters = [];
  final List<HdTrack> audio = [], subtitles = [];

  int chapterAt(double t) {
    var n = 0;
    while (n + 1 < chapters.length && chapters[n + 1] <= t + 0.02) {
      n++;
    }
    return n;
  }
}

class HdPlaylist {
  HdPlaylist._(this.root);
  final HdNode root;
  final List<HdTitle> titles = [];
  HdTitle? first;
  final List<HdSegment> applications = [];
  String language = '';
  String background = '';

  HdTitle? byId(String id) => titles.where((t) => t.id == id).firstOrNull;

  static HdPlaylist? parse(String text) {
    // (Protected discs put a header in front.)
    final at = text.indexOf('<?xml'), alt = text.indexOf('<Playlist');
    if (at < 0 && alt < 0) return null;
    final root = parsePage(text.substring(at >= 0 ? at : alt));
    if (root == null || root.name != 'Playlist') return null;
    final p = HdPlaylist._(root);
    Iterable<HdNode> all(HdNode n, String name) => n.children.where((c) => c.name == name);
    p.background = root.all.where((n) => n.name == 'MainVideoDefaultColor').firstOrNull?.attrs['color'] ?? '';
    final set = all(root, 'TitleSet').firstOrNull;
    if (set == null) return null;
    p.language = set.attrs['defaultLanguage'] ?? '';
    final base = (double.tryParse((set.attrs['timeBase'] ?? '').replaceAll('fps', '')) ?? 60).clamp(1, 120).toDouble();
    double time(String? s) => s == null ? 0 : hdTime(s, base) ?? 0;
    HdSegment segment(HdNode n, double whole) => HdSegment(n.attrs['src'] ?? '', time(n.attrs['titleTimeBegin']),
        n.attrs['titleTimeEnd'] == null ? whole : time(n.attrs['titleTimeEnd']), int.tryParse(n.attrs['zOrder'] ?? '') ?? 0,
        n.attrs['autorun'] != 'false', n.attrs['language'] ?? '');
    HdTitle title(HdNode n, int number) {
      final t = HdTitle(n, number)..seconds = time(n.attrs['titleDuration']);
      for (final c in all(n, 'PrimaryAudioVideoClip')) {
        t.hasVideo = true;
        final end = time(c.attrs['titleTimeEnd']);
        if (n.attrs['titleDuration'] == null && end > t.seconds) t.seconds = end;
      }
      for (final s in all(n, 'ApplicationSegment').take(4000)) {
        t.segments.add(segment(s, t.seconds));
      }
      for (final l in all(n, 'ScheduledControlList')) {
        for (final e in l.children.take(20000)) {
          final at = time(e.attrs['titleTime']);
          if (e.name == 'Event') t.events.add((e.id ?? '', at));
          if (e.name == 'PauseAt') t.pauses.add(at);
        }
      }
      for (final l in all(n, 'ChapterList')) {
        t.chapters.addAll(all(l, 'Chapter').take(1000).map((c) => time(c.attrs['titleTimeBegin'])));
      }
      t.chapters.sort();
      for (final l in all(n, 'TrackNavigationList')) {
        for (final a in l.children.take(200)) {
          final k = HdTrack(int.tryParse(a.attrs['track'] ?? '') ?? 0, (a.attrs['langcode'] ?? '').split(':').first,
              a.attrs['selectable'] != 'false', a.attrs['forced'] == 'true');
          if (a.name == 'AudioTrack') t.audio.add(k);
          if (a.name == 'SubtitleTrack') t.subtitles.add(k);
        }
      }
      return t;
    }

    var i = 0;
    for (final n in all(set, 'Title').take(1000)) {
      i++;
      final number = int.tryParse(n.attrs['titleNumber'] ?? '') ?? i;
      if (number > 0 && p.titles.every((t) => t.number != number)) p.titles.add(title(n, number));
    }
    final f = all(set, 'FirstPlayTitle').firstOrNull;
    if (f != null) p.first = title(f, 0);
    for (final n in all(set, 'PlaylistApplication').take(50)) {
      p.applications.add(segment(n, double.infinity));
    }
    return p.titles.isEmpty ? null : p;
  }
}
