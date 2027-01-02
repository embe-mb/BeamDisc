import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'api.dart';

/// The files in a packed memory (see the server's saves.rs); null: deleted.
Map<String, Uint8List?> unpackSaves(Uint8List b) {
  final out = <String, Uint8List?>{};
  var at = 0;
  while (at < b.length) {
    final end = b.indexOf(10, at);
    if (end < 0) throw const FormatException('cut off');
    final line = utf8.decode(b.sublist(at, end)).split('\t');
    if (line.length != 2 || !safeSavePath(line[0])) throw const FormatException('not a file of a disc');
    at = end + 1;
    if (line[1] == '-') {
      out[line[0]] = null;
      continue;
    }
    final n = int.tryParse(line[1]) ?? -1;
    if (n < 0 || at + n >= b.length || b[at + n] != 10) throw const FormatException('cut off');
    out[line[0]] = b.sublist(at, at + n);
    at += n + 1;
  }
  return out;
}

Uint8List packSaves(Map<String, Uint8List?> files) {
  final out = BytesBuilder(copy: false);
  for (final e in files.entries) {
    final d = e.value;
    out.add(utf8.encode('${e.key}\t${d?.length ?? '-'}\n'));
    if (d != null) out
      ..add(d)
      ..addByte(10);
  }
  return out.takeBytes();
}

final _notInNames = RegExp(r'[\x00-\x1f\x7f\\:*?"<>|]');
final _device = RegExp(r'^(con|prn|aux|nul|com.|lpt.)\s*(\.|$)', caseSensitive: false);

/// A relative path that stays inside the disc's own folder on every system,
/// as the server has it too.
bool safeSavePath(String p) {
  final parts = p.split('/');
  return utf8.encode(p).length <= 240 &&
      parts.length >= 2 &&
      parts.length <= 12 &&
      (parts.first == 'ada' || parts.first == 'buda') &&
      parts.every((n) =>
          n.isNotEmpty && !n.endsWith('.') && !n.endsWith(' ') && !n.startsWith(' ') && !n.contains(_notInNames) && !_device.hasMatch(n));
}

/// What disc programs save (bookmarks, settings, scores), like the memory
/// inside a disc player. The server keeps one for every profile; while a
/// disc plays it's in a folder here, and what changed goes back.
///
/// Without a connection the folder is simply used as it is. What couldn't be
/// sent then is sent the next time.
class DiscSaves {
  DiscSaves(this.dir, {required Future<Uint8List> Function() get, required Future<void> Function(Uint8List) put})
      : _get = get,
        _put = put;

  /// Holds "ada" and "buda", which mpv's bluray-saves-dir expects.
  final Directory dir;
  final Future<Uint8List> Function() _get;
  final Future<void> Function(Uint8List) _put;

  static const _maxFile = 4 << 20, _maxSend = 6 << 20;

  /// One at a time: the disc before this one may still be sending.
  static Future<void> _turn = Future.value();

  /// The memory of who is signed in, or null when it can't be had.
  static Future<DiscSaves?> of(BeamDiscApi api) async {
    final who = api.account?.id;
    if (who == null) return null;
    try {
      final data = await getApplicationSupportDirectory();
      final server = sha256.convert(utf8.encode(api.base.toString())).toString().substring(0, 16);
      final user = sha256.convert(utf8.encode(who)).toString().substring(0, 16);
      final dir = Directory('${data.path}/disc-saves/$server-$user');
      await dir.create(recursive: true);
      return DiscSaves(dir, get: api.saves, put: api.putSaves);
    } on Exception {
      return null;
    }
  }

  File get _record => File('${dir.path}/sent.json');

  /// What the server and this folder last agreed on: path and contents' hash.
  Future<Map<String, String>> _agreed() async {
    try {
      return (jsonDecode(await _record.readAsString()) as Map<String, dynamic>).cast<String, String>();
    } on Object {
      return {};
    }
  }

  Future<void> _agree(Map<String, String> m) async {
    final tmp = File('${_record.path}.tmp');
    await tmp.writeAsString(jsonEncode(m), flush: true);
    await tmp.rename(_record.path);
  }

  static String _hash(Uint8List b) => sha256.convert(b).toString();

  Future<Map<String, Uint8List>> _here() async {
    final out = <String, Uint8List>{};
    for (final top in ['ada', 'buda']) {
      final d = Directory('${dir.path}/$top');
      if (!await d.exists()) continue;
      await for (final f in d.list(recursive: true, followLinks: false)) {
        if (f is! File) continue;
        final path = f.path.substring(dir.path.length + 1).replaceAll('\\', '/');
        if (!safeSavePath(path) || out.length >= 1500) continue;
        try {
          if (await f.length() <= _maxFile) out[path] = await f.readAsBytes();
        } on FileSystemException {
          // Being written just now: the next time.
        }
      }
    }
    return out;
  }

  Future<void> _inTurn(Future<void> Function() work) {
    final mine = _turn.then((_) => work()).catchError((_) {});
    _turn = mine;
    return mine;
  }

  /// Before a disc starts: bring the folder up to date. What was saved here
  /// and never sent stays. Never throws, and never takes long.
  Future<void> fetch() => _inTurn(() async {
        final got = unpackSaves(await _get().timeout(const Duration(seconds: 5)));
        final here = await _here();
        final agreed = await _agreed();
        for (final path in {...got.keys, ...here.keys}) {
          final theirs = got[path], ours = here[path];
          final unsent = ours == null ? agreed.containsKey(path) && theirs != null && agreed[path] == _hash(theirs) : agreed[path] != _hash(ours);
          if (unsent) continue;
          final f = File('${dir.path}/$path');
          if (theirs == null) {
            if (ours != null) await f.delete();
            agreed.remove(path);
          } else {
            if (ours == null || _hash(ours) != _hash(theirs)) {
              await f.parent.create(recursive: true);
              await f.writeAsBytes(theirs, flush: true);
            }
            agreed[path] = _hash(theirs);
          }
        }
        await _agree(agreed);
      });

  /// Puts what isn't in the folder yet there, before every [send].
  Future<void> Function()? beforeSend;

  /// An HD DVD's scripts save in one file, which goes along with the rest.
  File hdDvd(String disc) => File('${dir.path}/buda/hddvd/$disc.json');

  Future<Map<String, String>?> readHdDvd(String disc) async {
    try {
      return (jsonDecode(await hdDvd(disc).readAsString()) as Map).cast<String, String>().map(MapEntry.new);
    } on Object {
      return null;
    }
  }

  Future<void> writeHdDvd(String disc, Map<String, String> kept) async {
    final b = utf8.encode(jsonEncode(kept));
    if (b.length > _maxFile) return;
    final f = hdDvd(disc), tmp = File('${dir.path}/hddvd.tmp');
    await f.parent.create(recursive: true);
    await tmp.writeAsBytes(b, flush: true);
    await tmp.rename(f.path);
  }

  /// Send what the disc has saved since. Never throws.
  Future<void> send() => _inTurn(() async {
        await beforeSend?.call();
        final here = await _here();
        final agreed = await _agreed();
        final changes = <String, Uint8List?>{};
        var size = 0;
        for (final e in here.entries) {
          if (agreed[e.key] == _hash(e.value) || size + e.value.length > _maxSend) continue;
          changes[e.key] = e.value;
          size += e.value.length;
        }
        for (final gone in agreed.keys.where((p) => !here.containsKey(p))) {
          // Too large or being written isn't the same as deleted.
          if (!await File('${dir.path}/$gone').exists()) changes[gone] = null;
        }
        if (changes.isEmpty) return;
        await _put(packSaves(changes)).timeout(const Duration(seconds: 20));
        for (final e in changes.entries) {
          final d = e.value;
          d == null ? agreed.remove(e.key) : agreed[e.key] = _hash(d);
        }
        await _agree(agreed);
      });
}
