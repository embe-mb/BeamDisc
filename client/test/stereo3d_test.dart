import 'package:beamdisc/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test("a menu can be pointed at in either eye's picture", () {
    expect(Stereo3d.off.onEye(0.75, 0.75), (0.75, 0.75));
    expect(Stereo3d.redCyan.onEye(0.75, 0.75), (0.75, 0.75));
    expect(Stereo3d.sideBySide.onEye(0.25, 0.3), (0.5, 0.3));
    expect(Stereo3d.sideBySide.onEye(0.75, 0.3), (0.5, 0.3));
    expect(Stereo3d.topBottom.onEye(0.3, 0.75), (0.3, 0.5));
  });

  test('3D is off until chosen, and the choice is kept', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await PlayerPrefs.stereo3d(), Stereo3d.off);
    expect(await PlayerPrefs.swapEyes(), isFalse);
    for (final m in Stereo3d.values) {
      await PlayerPrefs.setStereo3d(m);
      expect(await PlayerPrefs.stereo3d(), m);
    }
    expect(Stereo3d.from('something else'), Stereo3d.off);
  });
}
