/// The files an HD DVD's menus are made of: those in the disc's ADV_OBJ
/// folder, many of them inside archives (.aca), read when they're needed.
library;

import 'dart:convert';
import 'dart:typed_data';

/// Bytes [from]..[from]+[length] of file [i] in the list.
typedef HdFetch = Future<Uint8List> Function(int i, int from, int length);

class _Entry {
  _Entry(this.file, this.from, this.size);
  final int file, from, size;
}

class HdFiles {
  HdFiles(this._fetch, List<({String name, int size})> files, {this.playlist = 'VPLST000.XPL'}) {
    for (var i = 0; i < files.length; i++) {
      _files[files[i].name.toLowerCase()] = _Entry(i, 0, files[i].size);
    }
  }

  factory HdFiles.fromJson(Map<String, dynamic> j, HdFetch fetch) {
    return HdFiles(fetch, [
      for (final f in j['files'] as List) (name: f['name'] as String, size: f['size'] as int),
    ], playlist: j['playlist'] as String);
  }

  static const _max = 64 << 20;
  final HdFetch _fetch;
  final String playlist;
  final _files = <String, _Entry>{};
  final _archives = <String, Future<Map<String, _Entry>>>{};

  /// Small files read so far (pages and scripts name each other often).
  final _kept = <String, Uint8List>{};

  static const root = 'file:///dvddisc/adv_obj/';

  /// What an archive holds. It starts with "HDDVDACA", how many files at 12,
  /// and from 32 an entry each: where, how long, a checksum, a type and the
  /// name.
  Future<Map<String, _Entry>> _read(_Entry a) async {
    var b = await _fetch(a.file, 0, a.size < 65536 ? a.size : 65536);
    if (b.length < 32 || latin1.decode(b.sublist(0, 8)) != 'HDDVDACA') return const {};
    final n = ByteData.sublistView(b).getUint16(12);
    final out = <String, _Entry>{};
    var at = 32;
    for (var i = 0; i < n; i++) {
      if (at + 14 + 255 + 32 > b.length && b.length < a.size) {
        b = await _fetch(a.file, 0, (b.length * 4).clamp(0, a.size));
      }
      if (at + 14 > b.length) break;
      final d = ByteData.sublistView(b);
      final from = d.getUint32(at), size = d.getUint32(at + 4), len = b[at + 13];
      if (at + 14 + len > b.length) break;
      final name = latin1.decode(b.sublist(at + 14, at + 14 + len));
      if (from + size <= a.size && name.isNotEmpty) out.putIfAbsent(name.toLowerCase(), () => _Entry(a.file, a.from + from, size));
      at += 14 + len + 32;
    }
    return out;
  }

  Future<_Entry?> _find(String uri) async {
    final u = uri.trim().replaceAll('\\', '/').toLowerCase();
    if (!u.startsWith(root)) return null;
    final p = u.substring(root.length).split('/').where((s) => s.isNotEmpty).toList();
    if (p.isEmpty) return null;
    final f = _files[p.first];
    if (f == null || p.length == 1) return f;
    final a = await (_archives[p.first] ??= _read(f));
    return a[p.sublist(1).join('/')] ?? a[p.last];
  }

  /// Its size, or null when the disc doesn't have it.
  Future<int?> size(String uri) async => (await _find(uri))?.size;

  /// A file by its address, or null when the disc doesn't have it.
  Future<Uint8List?> read(String uri, {int max = _max}) async {
    final key = uri.toLowerCase();
    final kept = _kept[key];
    if (kept != null) return kept;
    final e = await _find(uri);
    if (e == null || e.size > max) return null;
    final b = await _fetch(e.file, e.from, e.size);
    if (b.length != e.size) return null;
    if (b.length < 256 << 10) {
      if (_kept.length > 400) _kept.clear();
      _kept[key] = b;
    }
    return b;
  }
}
