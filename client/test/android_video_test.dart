import 'package:beamdisc/android_video.dart';
import 'package:beamdisc/api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DVDs are decoded in software, Blu-rays by the hardware decoder', () {
    for (final arm32 in [true, false]) {
      expect(androidVideoOptions(kind: DiscKind.dvdVideo, arm32: arm32)['hwdec'], 'no');
      expect(androidVideoOptions(kind: DiscKind.bluray, arm32: arm32)['hwdec'], 'mediacodec,mediacodec-copy');
    }
  });

  test('only the 32-bit build uses the fast scalers', () {
    expect(androidVideoOptions(kind: DiscKind.dvdVideo, arm32: true)['scale'], 'bilinear');
    expect(androidVideoOptions(kind: DiscKind.dvdVideo, arm32: false).keys, ['hwdec']);
    expect(androidVideoOptions(kind: DiscKind.bluray, arm32: false).keys, ['hwdec']);
  });

  test('the phone shows a disc at a rate that is a whole multiple of its frames', () {
    const pixel = [(1, 60.0), (2, 120.00001)];
    expect(pickAndroidMode(fps: 60000 / 1001, modes: pixel), 1); // NTSC DVD: 60 Hz
    expect(pickAndroidMode(fps: 24000 / 1001, modes: pixel), 2); // film Blu-ray: 120 Hz
    // PAL: nothing fits, so the rate where it shows least; a TV isn't made
    // to go dark for that.
    expect(pickAndroidMode(fps: 50, modes: pixel), 2);
    expect(pickAndroidMode(fps: 50, modes: pixel, television: true), isNull);
    // Film where only 60 and 90 Hz exist: a steady 3:2.
    expect(pickAndroidMode(fps: 24000 / 1001, modes: [(1, 60.0), (2, 90.0)]), 1);
    expect(pickAndroidMode(fps: 60000 / 1001, modes: [(1, 30.0)]), isNull); // slower than the disc
    expect(pickAndroidMode(fps: 50, modes: [(1, 60.0), (3, 50.0)]), 3);
    expect(pickAndroidMode(fps: 50, modes: pixel, prefer: 60), 1);
  });
}
