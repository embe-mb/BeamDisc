import 'package:beamdisc/tracks.dart';
import 'package:flutter_test/flutter_test.dart';

/// mpv track-list entries as mpv reported them for these discs' main titles.
Map<String, dynamic> t(String type, int id, int src, String lang, String codec) =>
    {'type': type, 'id': id, 'src-id': src, if (lang.isNotEmpty) 'lang': lang, 'codec': codec};

List<String> labels(List<TrackChoice> c) => [for (final x in c) x.label];

void main() {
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
        ['English 1', 'English 2 (Commentary)']);
  });

  test('no IFO data (Blu-ray, menus): mpv languages, still named and numbered, no CC', () {
    final mpv = [
      t('sub', 1, 0x1200, 'eng', 'hdmv_pgs_subtitle'),
      t('sub', 2, 0x1201, 'eng', 'hdmv_pgs_subtitle'),
      t('sub', 3, 0x1202, 'jpn', 'hdmv_pgs_subtitle'),
      t('sub', 4, 0x1203, '', 'hdmv_pgs_subtitle'),
      t('sub', 5, 0, '', 'eia_608'),
    ];
    expect(labels(buildTrackChoices(type: 'sub', mpvTracks: mpv)), ['English 1', 'English 2', 'Japanese', 'Unknown']);
  });

  test('language names', () {
    expect(languageName('EN'), 'English');
    expect(languageName('jpn'), 'Japanese');
    expect(languageName('xx'), 'XX');
    expect(languageName(''), 'Unknown');
  });
}
