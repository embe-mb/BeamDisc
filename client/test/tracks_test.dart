import 'package:beamdisc/tracks.dart';
import 'package:beamdisc/widgets/subtitle_badge.dart';
import 'package:flutter_test/flutter_test.dart';

/// mpv track-list entries as mpv reported them for these discs' main titles.
Map<String, dynamic> t(String type, int id, int src, String lang, String codec) =>
    {'type': type, 'id': id, 'src-id': src, if (lang.isNotEmpty) 'lang': lang, 'codec': codec};

List<String> labels(List<TrackChoice> c) => [for (final x in c) x.label];

void main() {
  test("a Blu-ray's always shown subtitles follow the sound's language", () {
    Map<String, dynamic> t(String type, int id, String? lang, {bool on = false, String codec = 'hdmv_pgs_subtitle'}) =>
        {'type': type, 'id': id, 'lang': lang, 'selected': on, 'codec': codec};
    final subs = [t('sub', 1, 'eng'), t('sub', 2, 'fra', on: true), t('sub', 3, 'fra')];
    expect(forcedSubtitlesFrom([t('audio', 1, 'eng', on: true), ...subs]), (id: '1', whole: false));
    expect(forcedSubtitlesFrom([t('audio', 1, 'fra', on: true), ...subs]), (id: '2', whole: false));
    expect(forcedSubtitlesFrom([t('audio', 1, 'jpn', on: true), ...subs]), (id: '2', whole: false));
    expect(forcedSubtitlesFrom([t('audio', 1, 'jpn', on: true), t('sub', 1, 'eng')]), isNull);
    expect(forcedSubtitlesFrom([t('audio', 1, 'eng', on: true), t('sub', 1, 'eng', codec: 'dvd_subtitle')]), isNull);
  });

  test('a DVD: what is shown with subtitles off comes from the track made for it', () {
    final mpv = [
      t('audio', 1, 0x80, 'en', 'ac3'),
      {...t('audio', 2, 0x81, '', 'ac3'), 'selected': true},
      t('sub', 1, 0x20, 'en', 'dvd_subtitle'),
      t('sub', 2, 0x22, 'ja', 'dvd_subtitle'),
    ];
    final late = t('sub', 3, 0x24, '', 'dvd_subtitle');
    final audio = [DiscTrack(lang: 'en', ids: [0x80]), DiscTrack(lang: 'ja', ids: [0x81])];
    final subs = [DiscTrack(lang: 'en', ids: [0x20, 0x21]), DiscTrack(lang: 'ja', ids: [0x22, 0x23]), DiscTrack(lang: 'ja', note: 'forced', ids: [0x24, 0x25])];
    expect(forcedSubtitlesFrom([...mpv, late], audio: audio, subs: subs), (id: '3', whole: true));
    // Not listed yet: nothing else takes its place.
    expect(forcedSubtitlesFrom(mpv, audio: audio, subs: subs), isNull);
    // None of its own: what the ordinary one marks. Never the commentary's.
    expect(forcedSubtitlesFrom(mpv, audio: audio, subs: subs.sublist(0, 2)), (id: '2', whole: false));
    expect(forcedSubtitlesFrom(mpv, audio: audio, subs: [DiscTrack(lang: 'ja', note: 'commentary', ids: [0x22])]), isNull);
    expect(forcedSubtitlesFrom(mpv, audio: audio, subs: const []), isNull);
  });

  test('a Japanese DVD: menu-named tracks become the IFO languages, one per language', () {
    final mpv = [
      t('audio', 1, 0x80, '', 'ac3'),
      t('sub', 1, 0x20, '', 'dvd_subtitle'),
      t('audio', 2, 0x81, 'ja', 'ac3'),
      t('sub', 2, 0x21, '', 'dvd_subtitle'),
      t('sub', 3, 0x22, 'en', 'dvd_subtitle'),
      t('sub', 4, 0x23, '', 'dvd_subtitle'),
    ];
    final audio = [DiscTrack(lang: 'en', ids: [0x80]), DiscTrack(lang: 'ja', ids: [0x81])];
    final subs = [DiscTrack(lang: 'ja', ids: [0x20, 0x21]), DiscTrack(lang: 'en', ids: [0x22, 0x23])];
    expect(buildTrackChoices(type: 'audio', mpvTracks: mpv, declared: audio),
        [const TrackChoice('1', 'English'), const TrackChoice('2', 'Japanese')]);
    expect(buildTrackChoices(type: 'sub', mpvTracks: mpv, declared: subs),
        [const TrackChoice('1', 'Japanese'), const TrackChoice('3', 'English')]);
  });

  test('a 16:9 DVD: numbered duplicates, closed captions only when asked', () {
    final mpv = [
      for (var i = 0; i < 5; i++) t('audio', i + 1, 0x80 + i, ['en', 'es', 'fr', 'en', 'en'][i], 'ac3'),
      for (var i = 0; i < 8; i++) t('sub', i + 1, 0x20 + i, ['en', '', 'es', '', 'es', '', 'fr', ''][i], 'dvd_subtitle'),
      t('sub', 9, 0, '', 'eia_608'),
    ];
    final audio = [
      DiscTrack(lang: 'en', ids: [0x80]),
      DiscTrack(lang: 'es', ids: [0x81]),
      DiscTrack(lang: 'fr', ids: [0x82]),
    ];
    final subs = [
      DiscTrack(lang: 'en', ids: [0x20, 0x21]),
      DiscTrack(lang: 'es', ids: [0x22, 0x23]),
      DiscTrack(lang: 'es', ids: [0x24, 0x25]),
      DiscTrack(lang: 'fr', ids: [0x26, 0x27]),
    ];
    // Streams the title doesn't declare (0x83, 0x84) stay out.
    expect(labels(buildTrackChoices(type: 'audio', mpvTracks: mpv, declared: audio)), ['English', 'Spanish', 'French']);
    expect(labels(buildTrackChoices(type: 'sub', mpvTracks: mpv, declared: subs)),
        ['English', 'Spanish 1', 'Spanish 2', 'French']);
    expect(labels(buildTrackChoices(type: 'sub', mpvTracks: mpv, declared: subs, showClosedCaptions: true)),
        ['English', 'Spanish 1', 'Spanish 2', 'French', 'Closed captions']);
  });

  test('three Japanese subtitles numbered in disc order', () {
    final mpv = [for (var i = 0; i < 8; i++) t('sub', i + 1, 0x20 + i, '', 'dvd_subtitle')];
    final subs = [
      DiscTrack(lang: 'ja', ids: [0x20, 0x21]),
      DiscTrack(lang: 'en', ids: [0x22, 0x23]),
      DiscTrack(lang: 'ja', ids: [0x24, 0x25]),
      DiscTrack(lang: 'ja', ids: [0x26, 0x27]),
    ];
    final c = buildTrackChoices(type: 'sub', mpvTracks: mpv, declared: subs);
    expect(labels(c), ['Japanese 1', 'English', 'Japanese 2', 'Japanese 3']);
    expect([for (final x in c) x.id], ['1', '3', '5', '7']);
  });

  test('commentary is marked, a stream mpv has not met yet is left out', () {
    final mpv = [
      t('audio', 1, 0x80, '', 'ac3'),
      t('audio', 2, 0x81, 'en', 'ac3'),
    ];
    final audio = [
      DiscTrack(lang: 'en', ids: [0x80]),
      DiscTrack(lang: 'en', note: 'commentary', ids: [0x81]),
      DiscTrack(lang: 'ja', ids: [0x82]),
    ];
    expect(labels(buildTrackChoices(type: 'audio', mpvTracks: mpv, declared: audio)),
        ['English', 'English (Commentary)']);
  });

  test('no IFO data (Blu-ray, menus): mpv languages, still named and numbered, no CC', () {
    final mpv = [
      t('sub', 1, 0x1200, 'eng', 'hdmv_pgs_subtitle'),
      t('sub', 2, 0x1201, 'eng', 'hdmv_pgs_subtitle'),
      t('sub', 3, 0x1202, 'jpn', 'hdmv_pgs_subtitle'),
      t('sub', 4, 0x1203, '', 'hdmv_pgs_subtitle'),
      t('sub', 5, 0, '', 'eia_608'),
    ];
    expect(labels(buildTrackChoices(type: 'sub', mpvTracks: mpv)), ['English 1', 'English 2', 'Japanese', 'Subtitles']);
  });

  test("a Blu-ray's picture-in-picture sound is no choice of its own", () {
    final mpv = [t('audio', 1, 0x1100, 'en', 'dts'), t('audio', 2, 0x1a00, '', 'dts')];
    expect(labels(buildTrackChoices(type: 'audio', mpvTracks: mpv)), ['English']);
  });

  test('a film that declares no subtitles has none, whatever the menu left behind', () {
    final mpv = [t('audio', 1, 0x80, 'en', 'ac3'), t('sub', 1, 0x20, '', 'dvd_subtitle'), t('sub', 2, 0, '', 'eia_608')];
    expect(buildTrackChoices(type: 'sub', mpvTracks: mpv, declared: const []), isEmpty);
    expect(labels(buildTrackChoices(type: 'sub', mpvTracks: mpv, declared: const [], showClosedCaptions: true)),
        ['Closed captions']);
    // Declared, but which stream it is couldn't be read: mpv's list then.
    expect(labels(buildTrackChoices(type: 'sub', mpvTracks: mpv, declared: const [DiscTrack(lang: 'en')])), ['Subtitles']);
  });

  test('what each audio track is, and its speakers', () {
    final mpv = [for (var i = 0; i < 5; i++) t('audio', i + 1, 0x80 + i, '', 'ac3')];
    final audio = [
      for (final (i, j) in [
        {'lang': 'en', 'codec': 'ac3', 'layout': '5.1'},
        {'lang': 'en', 'codec': 'ac3', 'layout': '2.0', 'surround': true},
        {'lang': 'en', 'codec': 'ac3', 'layout': '1.0', 'note': 'commentary'},
        {'lang': 'en', 'codec': 'ac3', 'layout': '2.0', 'note': 'alternate commentary'},
        {'lang': '', 'codec': 'ac3'},
      ].indexed)
        DiscTrack.fromJson({...j, 'ids': [0x80 + i]}),
    ];
    final c = buildTrackChoices(type: 'audio', mpvTracks: mpv, declared: audio);
    expect([for (final x in c) '${x.label} | ${x.detail}'], [
      'English 1 | Dolby Digital 5.1',
      'English 2 | Dolby Digital 2.0 Surround',
      'English (Commentary) | Dolby Digital 1.0 Mono',
      'English (Alternate commentary) | Dolby Digital 2.0 Stereo',
      'Audio | Dolby Digital',
    ]);
  });

  test('language names', () {
    expect(languageName('EN'), 'English');
    expect(languageName('jpn'), 'Japanese');
    expect(languageName('xx'), 'XX');
    expect(languageName(''), 'Unknown');
  });

  test('the tracks to begin with follow the language', () {
    const audio = [
      DiscTrack(lang: 'fr', ids: [0xC0]),
      DiscTrack(lang: 'en', note: 'commentary', ids: [0xC1]),
      DiscTrack(lang: 'en', ids: [0xC2]),
    ];
    const subs = [DiscTrack(lang: 'fr', ids: [0x20]), DiscTrack(lang: 'fr', note: 'forced', ids: [0x21])];
    expect(startingTracks(audio, subs, 'en'), (audio: 0xC2, sub: null));
    expect(startingTracks(audio, subs, 'fr'), (audio: 0xC0, sub: 0x21));
    expect(startingTracks(audio, subs, 'ja'), (audio: 0xC0, sub: 0x21));
    expect(startingTracks(const [], subs, 'ja'), (audio: null, sub: null));
  });

  test("a Super Video CD's subtitles, found by the server or not", () {
    final mpv = [
      {'id': 1, 'type': 'sub', 'codec': 'svcd_subtitle', 'src-id': 0x70},
      {'id': 2, 'type': 'sub', 'codec': 'eia_608', 'src-id': 0},
      {'id': 3, 'type': 'sub', 'codec': 'svcd_subtitle', 'src-id': 0x71},
    ];
    List<TrackChoice> with_(List<DiscTrack> d) => buildTrackChoices(type: 'sub', mpvTracks: mpv, declared: d);
    const both = [TrackChoice('1', 'Subtitles 1'), TrackChoice('3', 'Subtitles 2')];
    expect(with_(const [DiscTrack(lang: '', codec: 'ogt', ids: [0x70]), DiscTrack(lang: '', codec: 'ogt', ids: [0x71])]), both);
    expect(with_(const [DiscTrack(lang: '', codec: 'ogt', ids: [0x70])]), both);
    expect(with_(const []), both);
    expect(SubtitleKind.ofCodec(with_(const []).first.codec), SubtitleKind.svcd);
  });
}
