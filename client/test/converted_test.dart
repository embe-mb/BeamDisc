import 'package:beamdisc/converted.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only a server that says so converts HD DVDs', () {
    expect(ConvertAbility.fromJson({'hd': true, 'rates': [4]}).hdDvd, isFalse);
    expect(ConvertAbility.fromJson({'hd': true, 'hddvd': true, 'rates': [4]}).hdDvd, isTrue);
  });

  const rates = [10, 8, 6, 4, 3, 2];

  test('offers what the connection can carry', () {
    expect(suggestRate(rates, 25e6), 10);
    expect(suggestRate(rates, 13e6), 8);
    expect(suggestRate(rates, 1e6), 2);
    expect(suggestRate(rates, 25e6, now: 10), 8);
    expect(suggestRate(rates, 3.1e6, now: 6), 2);
    expect(suggestRate(rates, 25e6, now: 2), null);
    expect(suggestRate(const [], 25e6), null);
  });

  test('averages the speed over half a minute', () {
    final m = SpeedMeter();
    expect(m.average, 0);
    for (var i = 0; i < 40; i++) {
      m.add(100);
    }
    for (var i = 0; i < 30; i++) {
      m.add(i.isEven ? 0 : 20);
    }
    expect(m.average, 10);
  });

  test('names the qualities', () {
    expect(rateLabel(null), 'Original');
    expect(rateLabel(6), '6 Mbit/s · 1080p');
    expect(rateLabel(4), '4 Mbit/s · 720p');
  });

  test('finds the playlist in a title name', () {
    expect(playlistNumber('title: 12 (02:54:40) (00800.mpls)'), 800);
    expect(playlistNumber('title: 12'), null);
  });

  test('reads what the server says', () {
    final c = Conversion.fromJson({
      'id': 'a',
      'url': '/x',
      'rate': 6,
      'chapters': [0, 61.5, 300],
      'audio': [
        {'pid': 4352, 'lang': 'eng', 'codec': 'truehd', 'channels': 8},
        {'pid': 4353, 'lang': 'spa', 'codec': 'ac3', 'channels': 6}
      ],
      'subs': [
        {'pid': 4608, 'lang': 'eng', 'codec': 'pgs', 'channels': 0}
      ],
      'playing_audio': 4352,
      'playing_sub': null,
    });
    expect(c.choices('audio').map((t) => '${t.id} ${t.label} ${t.detail}'),
        ['4352 English Dolby TrueHD 7.1', '4353 Spanish Dolby Digital 5.1']);
    expect(c.choices('sub').single.id, '4608');
    expect(c.chapterAt(const Duration(seconds: 61)), 0);
    expect(c.chapterAt(const Duration(seconds: 62)), 1);
    expect(c.playingSub, null);
  });
}
