import 'package:beamdisc/api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a resume point carries the tracks that were on', () {
    final r = ResumePoint.fromJson({'title': 3, 'pos': 600, 'dur': 7200, 'audio': 4352, 'sub': 4608})!;
    expect((r.title, r.position.inSeconds, r.audio, r.sub), (3, 600, 4352, 4608));
  });

  test('subtitles off is not the same as not known', () {
    expect(ResumePoint.fromJson({'title': 3, 'pos': 600, 'dur': 7200, 'sub': 0})!.sub, 0);
    // A server from before the tracks were kept.
    final old = ResumePoint.fromJson({'title': 3, 'pos': 600, 'dur': 7200})!;
    expect((old.audio, old.sub), (null, null));
  });
}
