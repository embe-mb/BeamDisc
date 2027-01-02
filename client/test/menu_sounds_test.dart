import 'dart:convert';

import 'package:beamdisc/menu_sounds.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test("the disc's menu sound is read from mpv's value, and nothing else is", () {
    final wav = List.generate(60, (i) => i);
    expect(MenuSounds.soundOf('3:${base64Encode(wav)}'), wav);
    for (final bad in ['', '3', ':AAAA', '3:', '3:AAAA', '3:not base64!']) {
      expect(MenuSounds.soundOf(bad), isNull, reason: bad);
    }
  });
}
