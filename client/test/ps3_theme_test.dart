import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:beamdisc/ps3_theme.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> u32(List<int> v) => [for (final n in v) for (final s in [24, 16, 8, 0]) (n >> s) & 255];
List<int> u16(List<int> v) => [for (final n in v) ...[n >> 8, n & 255]];

/// A small picture in the console's own format.
List<int> gim(int w, int h) => [
      ...ascii.encode('.GIM1.00'), ...List.filled(8, 0), //
      ...u16([2, 0]), ...u32([0x70 + w * h * 4, 16, 16]),
      ...u16([3, 0]), ...u32([0x60 + w * h * 4, 16, 16]),
      ...u16([4, 0]), ...u32([0x50 + w * h * 4, 0x50 + w * h * 4, 16]),
      ...u16([48, 0, 3, 0, w, h, 32, 16]), ...List.filled(12, 0), ...u32([64]), ...List.filled(32, 0),
      for (var i = 0; i < w * h; i++) ...[i, 2, 3, 255],
    ];

Uint8List theme({List<int>? icon}) {
  final strings = <int>[], at = <String, int>{};
  int s(String t) => at[t] ??= () {
        final n = strings.length;
        strings.addAll([...utf8.encode(t), 0]);
        return n;
      }();
  final pic = icon ?? zlib.encode(gim(4, 2)), jpg = [0xff, 0xd8, 0xff, 0xe0, ...List.filled(30, 7)];
  final ids = [...u32([0]), ...ascii.encode('icon_video'), 0];
  List<int> el(String n, List<List<int>> attrs) =>
      [...u32([s(n), attrs.length, 0, 0, 0, 0, 0]), for (final a in attrs) ...u32(a)];
  final tree = [
    ...el('theme', []),
    ...el('icon', [[s('src'), 6, 0, pic.length], [s('id'), 7, 0, 0]]),
    ...el('info', [[s('name'), 3, s('My theme'), 8], [s('author'), 3, s('Me'), 2]]),
    ...el('bgimage', [[s('hd'), 6, pic.length, jpg.length]]),
  ];
  final a = 64 + tree.length, c = a + ids.length, f = c + strings.length;
  return Uint8List.fromList([
    ...ascii.encode('P3TF'), ...u32([0x110, 64, tree.length, a, ids.length, c, strings.length, f, 0, f, 0, f, pic.length + jpg.length, 0, 0]),
    ...tree, ...ids, ...strings, ...pic, ...jpg,
  ]);
}

void main() {
  test('a theme is read', () {
    final t = Ps3Theme.read(theme())!;
    expect((t.name, t.author), ('My theme', 'Me'));
    expect(t.background!.file!.length, 34);
    final i = t.icons['icon_video']!;
    expect((i.width, i.height, i.rgba!.length), (4, 2, 32));
    expect(i.rgba!.sublist(4, 8), [1, 2, 3, 255]);
  });

  test('a damaged one never does harm', () {
    final whole = theme();
    expect(Ps3Theme.read(Uint8List(0)), isNull);
    expect(Ps3Theme.read(Uint8List.fromList(List.filled(200, 7))), isNull);
    for (var n = 0; n < whole.length; n++) {
      Ps3Theme.read(Uint8List.sublistView(whole, 0, n));
      for (final v in [0, 0x7f, 0xff]) {
        Ps3Theme.read(Uint8List.fromList(whole)..[n] = v);
      }
    }
    // Far more in it than a picture can need: left out.
    expect(Ps3Theme.read(theme(icon: zlib.encode(Uint8List(20 << 20))))!.icons, isEmpty);
  });

  final own = Platform.environment['BEAMDISC_P3T'];
  test('a real theme', () {
    final t = Ps3Theme.read(File(own!).readAsBytesSync())!;
    expect(t.name, isNotEmpty);
    expect(t.background, isNotNull);
    expect(t.icons.length, greaterThan(6));
  }, skip: own == null);
}
