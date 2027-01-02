import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A picture in a PlayStation 3 theme: a JPEG or PNG file, or plain dots.
class Ps3Picture {
  const Ps3Picture.file(Uint8List this.file)
      : rgba = null,
        width = 0,
        height = 0;
  const Ps3Picture.dots(Uint8List this.rgba, this.width, this.height) : file = null;
  final Uint8List? file, rgba;
  final int width, height;
}

/// A PlayStation 3 theme (.p3t): its name, its first background and the
/// icons of the console's menu. The file is untrusted: everything in it is
/// checked against its size, and what can't be read is left out.
class Ps3Theme {
  Ps3Theme._(this.name, this.author, this.background, this.icons);
  final String name, author;
  final Ps3Picture? background;

  /// By the format's own names: icon_video, icon_music...
  final Map<String, Ps3Picture> icons;

  /// What the mockup shows.
  static const wanted = [
    'icon_user', 'icon_newuser', 'icon_setting', 'icon_photo', 'icon_music', 'icon_video', 'icon_tv', 'icon_game', //
    'icon_network', 'icon_friend', 'icon_setting_item', 'icon_ms',
  ];

  /// Null when it isn't a theme.
  static Ps3Theme? read(Uint8List b) {
    try {
      return _Reader(b).theme();
    } on RangeError {
      return null;
    } on FormatException {
      return null;
    }
  }
}

class _Reader {
  _Reader(this.b) : d = ByteData.sublistView(b);
  final Uint8List b;
  final ByteData d;
  late final int tree = _u(8), treeSize = _u(12), ids = _u(16), strings = _u(24), files = _u(48), filesSize = _u(52);
  static const _none = 0xffffffff;

  int _u(int at) => d.getUint32(at);

  String _text(int at) {
    final end = b.indexOf(0, at);
    if (end < 0 || end - at > 1024) throw const FormatException('no end');
    return utf8.decode(b.sublist(at, end), allowMalformed: true);
  }

  Ps3Theme? theme() {
    if (b.length < 64 || _u(0) != 0x50335446) return null; // "P3TF"
    var name = '', author = '';
    Ps3Picture? background;
    final icons = <String, Ps3Picture>{};
    // The elements lie one after the other: each says how many attributes
    // of 16 bytes follow its 28.
    var at = tree;
    final end = tree + treeSize;
    for (var n = 0; at + 28 <= end && n < 4000; n++) {
      final kind = _text(strings + _u(at));
      final count = _u(at + 4);
      if (count > 64) throw const FormatException('too many attributes');
      final said = <String, (int, int, int)>{
        for (var i = 0; i < count; i++)
          _text(strings + _u(at + 28 + i * 16)): (_u(at + 32 + i * 16), _u(at + 36 + i * 16), _u(at + 40 + i * 16)),
      };
      at += 28 + count * 16;
      String text(String k) => switch (said[k]) { (3, final o, _) => _text(strings + o), _ => '' };
      if (kind == 'info') {
        name = text('name');
        author = text('author');
      } else if (kind == 'bgimage') {
        background ??= _picture(said['hd']) ?? _picture(said['sd']);
      } else if (kind == 'icon' && said['id'] != null) {
        final (type, o, _) = said['id']!;
        // An id is kept with the element it belongs to in front.
        final id = type == 7 || type == 8 ? _text(ids + o + 4) : '';
        if (Ps3Theme.wanted.contains(id)) {
          final p = _picture(said['src']);
          if (p != null) icons[id] = p;
        }
      }
    }
    return Ps3Theme._(name.trim(), author.trim(), background, icons);
  }

  Ps3Picture? _picture((int, int, int)? of) {
    if (of == null) return null;
    final (type, at, size) = of;
    if (type != 6 || size < 16 || size == _none || at + size > filesSize || files + at + size > b.length) return null;
    var f = Uint8List.sublistView(b, files + at, files + at + size);
    if (_isFile(f)) return Ps3Picture.file(f);
    if (f[0] == 0x78) {
      final u = _inflate(f);
      if (u == null) return null;
      f = u;
    }
    return _isFile(f) ? Ps3Picture.file(f) : _gim(f);
  }

  static bool _isFile(Uint8List f) =>
      f.length > 8 && ((f[0] == 0xff && f[1] == 0xd8 && f[2] == 0xff) || (f[0] == 0x89 && f[1] == 0x50 && f[2] == 0x4e && f[3] == 0x47));

  /// Unpacked, but never to more than a full background's size.
  static Uint8List? _inflate(Uint8List f) {
    const most = 1920 * 1088 * 4 + 4096;
    final out = BytesBuilder(copy: false);
    final z = RawZLibFilter.inflateFilter();
    try {
      z.process(f, 0, f.length);
      for (var p = z.processed(); p != null; p = z.processed()) {
        out.add(p);
        if (out.length > most) return null;
      }
    } on FormatException {
      return null;
    }
    return out.takeBytes();
  }

  /// The console's own picture format, in its usual form: four bytes a dot,
  /// red first, row by row.
  static Ps3Picture? _gim(Uint8List f) {
    if (f.length < 128 || ascii.decode(f.sublist(0, 4), allowInvalid: true) != '.GIM') return null;
    final d = ByteData.sublistView(f);
    var at = 16;
    for (var n = 0; at + 16 <= f.length && n < 32; n++) {
      final kind = d.getUint16(at), next = d.getUint32(at + 8), data = at + d.getUint32(at + 12);
      if (kind == 4) {
        if (data + 32 > f.length) return null;
        final format = d.getUint16(data + 4), order = d.getUint16(data + 6), w = d.getUint16(data + 8), h = d.getUint16(data + 10);
        final dots = data + d.getUint32(data + 28);
        if (format != 3 || order != 0 || w == 0 || h == 0 || w > 1920 || h > 1088 || dots + w * h * 4 > f.length) return null;
        return Ps3Picture.dots(f.sublist(dots, dots + w * h * 4), w, h);
      }
      // The outer ones hold the others.
      final step = kind == 2 || kind == 3 ? 16 : next;
      if (step < 16) return null;
      at += step;
    }
    return null;
  }
}
