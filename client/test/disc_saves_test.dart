import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:beamdisc/disc_saves.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List b(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  // A server's side of it, as saves.rs has it.
  final server = <String, Uint8List>{};
  var online = true;
  late Directory root;
  DiscSaves device(String name) => DiscSaves(Directory('${root.path}/$name')..createSync(),
      get: () async => online ? packSaves(server) : throw const SocketException('off'),
      put: (d) async {
        if (!online) throw const SocketException('off');
        unpackSaves(d).forEach((p, v) => v == null ? server.remove(p) : server[p] = v);
      });
  File at(DiscSaves s, String p) => File('${s.dir.path}/$p');
  void save(DiscSaves s, String p, String v) => at(s, p)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(v);

  setUp(() {
    root = Directory.systemTemp.createTempSync('beamdisc-saves');
    server.clear();
    online = true;
  });
  tearDown(() => root.deleteSync(recursive: true));

  const mark = 'ada/7fff/4000/1/Feature';

  test("what an HD DVD's scripts keep follows along too, and is only written before it's sent", () async {
    final tv = device('tv'), phone = device('phone');
    await tv.fetch();
    expect(await tv.readHdDvd('d1'), isNull);
    var kept = {'f/file:///required/marks': 'AAA='};
    tv.beforeSend = () => tv.writeHdDvd('d1', kept);
    await tv.send();
    await phone.fetch();
    expect(await phone.readHdDvd('d1'), kept);
    expect(await phone.readHdDvd('d2'), isNull);
    kept = {};
    await tv.send();
    await phone.fetch();
    expect(await phone.readHdDvd('d1'), isEmpty);
    // Damaged: as if there were none.
    phone.hdDvd('d1').writeAsStringSync('{"a":1}');
    expect(await phone.readHdDvd('d1'), isNull);
  });

  test('a bookmark follows to another device, and so does deleting it', () async {
    final tv = device('tv'), phone = device('phone');
    await tv.fetch();
    save(tv, mark, 'one');
    await tv.send();
    await phone.fetch();
    expect(at(phone, mark).readAsStringSync(), 'one');
    save(phone, mark, 'one two');
    await phone.send();
    await tv.fetch();
    expect(at(tv, mark).readAsStringSync(), 'one two');
    at(tv, mark).deleteSync();
    await tv.send();
    expect(server, isEmpty);
    await phone.fetch();
    expect(at(phone, mark).existsSync(), isFalse);
  });

  test('what was saved without a connection is kept and sent later', () async {
    final tv = device('tv');
    save(tv, mark, 'one');
    await tv.send();
    online = false;
    await tv.fetch();
    save(tv, mark, 'offline');
    await tv.send();
    online = true;
    await tv.fetch();
    expect(at(tv, mark).readAsStringSync(), 'offline');
    await tv.send();
    expect(utf8.decode(server[mark]!), 'offline');
  });

  test('a file deleted without a connection stays deleted', () async {
    final tv = device('tv');
    save(tv, mark, 'one');
    await tv.send();
    online = false;
    at(tv, mark).deleteSync();
    await tv.send();
    online = true;
    await tv.fetch();
    expect(at(tv, mark).existsSync(), isFalse);
    await tv.send();
    expect(server, isEmpty);
  });

  test('nothing is written outside the folder', () async {
    for (final p in ['ada', 'x/a', '/ada/a', 'ada//a', 'ada/../../a', r'ada/a\b', 'ada/c:x', 'ada/nul.txt', 'ada/COM1', 'ada/a.', 'ada/ a', 'ada/a\u0001']) {
      expect(safeSavePath(p), isFalse, reason: p);
      final s = DiscSaves(root, get: () async => b('$p\t1\nx\n'), put: (_) async {});
      await s.fetch();
    }
    expect(root.listSync(recursive: true), isEmpty);
    expect(safeSavePath('buda/7fff/x y.txt'), isTrue);
    for (final bad in ['ada/a\t5\nhi\n', 'ada/a\t2\nhi', 'ada/a\t-1\n', 'ada/a 1\n', 'ada/a\t1']) {
      expect(() => unpackSaves(b(bad)), throwsFormatException);
    }
  });
}
