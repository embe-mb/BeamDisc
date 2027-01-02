import 'package:beamdisc/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('a remembered volume above 100% comes back as 100%', () async {
    SharedPreferences.setMockInitialValues({'player.volume': 105.0});
    expect(await PlayerPrefs.volume(), 100);
    await PlayerPrefs.setVolume(130);
    expect(await PlayerPrefs.volume(), 100);
    await PlayerPrefs.setVolume(40);
    expect(await PlayerPrefs.volume(), 40);
  });
}
