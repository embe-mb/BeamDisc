/// Draws the menus of an HD DVD over its picture.
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;

import 'page.dart';
import 'runtime.dart';

/// A colour as a page writes it: a name, "#rrggbb" or "rgba(r,g,b,a)", all of
/// 255.
Color? hdColor(String s) {
  s = s.trim().toLowerCase();
  if (s.startsWith('#') && (s.length == 7 || s.length == 9)) {
    final n = int.tryParse(s.substring(1), radix: 16);
    if (n == null) return null;
    return s.length == 7 ? Color(0xff000000 | n) : Color((n & 0xff) << 24 | n >> 8);
  }
  if (s.startsWith('rgb')) {
    final v = RegExp(r'[\d.]+').allMatches(s).map((m) => double.parse(m[0]!).round().clamp(0, 255)).toList();
    if (v.length < 3) return null;
    return Color.fromARGB(v.length > 3 ? v[3] : 255, v[0], v[1], v[2]);
  }
  return const {
    'black': Color(0xff000000), 'silver': Color(0xffc0c0c0), 'gray': Color(0xff808080), 'white': Color(0xffffffff),
    'maroon': Color(0xff800000), 'red': Color(0xffff0000), 'purple': Color(0xff800080), 'fuchsia': Color(0xffff00ff),
    'green': Color(0xff008000), 'lime': Color(0xff00ff00), 'olive': Color(0xff808000), 'yellow': Color(0xffffff00),
    'navy': Color(0xff000080), 'blue': Color(0xff0000ff), 'teal': Color(0xff008080), 'aqua': Color(0xff00ffff),
    'transparent': Color(0x00000000), //
  }[s];
}

/// The pictures and letters the menus use, read when first needed.
class HdMedia extends ChangeNotifier {
  HdMedia(this._read);
  final Future<Uint8List?> Function(String uri) _read;
  static const _most = 256 << 20;
  final _images = <String, ui.Image?>{};
  final _sizes = <String, Size>{};
  final _fonts = <String, bool>{};
  final _queue = <String>[];
  int _bytes = 0, _busy = 0;
  bool _gone = false;
  static int _of(ui.Image i) => i.width * i.height * 4;

  Size? natural(String uri) {
    image(uri);
    return _sizes[uri];
  }

  ui.Image? image(String uri, {bool soon = true}) {
    if (_images.containsKey(uri)) {
      final v = _images.remove(uri);
      return _images[uri] = v; // used last
    }
    _images[uri] = null;
    soon ? _queue.insert(0, uri) : _queue.add(uri);
    _next();
    return null;
  }

  void _next() {
    while (_busy < 4 && _queue.isNotEmpty) {
      _busy++;
      unawaited(_load(_queue.removeAt(0)).whenComplete(() {
        _busy--;
        if (!_gone) _next();
      }));
    }
  }

  Future<void> _load(String uri) async {
    try {
      final b = await _read(uri);
      if (b == null || _gone) return;
      final buffer = await ui.ImmutableBuffer.fromUint8List(b);
      final d = await ui.ImageDescriptor.encoded(buffer);
      if (d.width * d.height > 5000 * 5000) return;
      final i = (await (await d.instantiateCodec()).getNextFrame()).image;
      if (_gone) return i.dispose();
      _images.remove(uri);
      _images[uri] = i;
      _sizes[uri] = Size(i.width.toDouble(), i.height.toDouble());
      _bytes += _of(i);
      for (final k in [..._images.keys]) {
        if (_bytes <= _most) break;
        final old = _images[k];
        if (old == null || identical(old, i)) continue;
        _images.remove(k);
        _bytes -= _of(old);
        old.dispose();
      }
      notifyListeners();
    } catch (_) {
      // Not a picture: nothing is drawn for it.
    }
  }

  /// The family name a font file goes by, once it's there.
  String? font(String uri) {
    if (uri.isEmpty) return null;
    final v = _fonts[uri];
    if (v == null) {
      _fonts[uri] = false;
      unawaited(() async {
        final b = await _read(uri);
        if (b == null || _gone) return;
        try {
          await (FontLoader('hd:$uri')..addFont(Future.value(ByteData.sublistView(b)))).load();
          _fonts[uri] = true;
          if (!_gone) notifyListeners();
        } catch (_) {}
      }());
    }
    return v == true ? 'hd:$uri' : null;
  }

  @override
  void dispose() {
    _gone = true;
    _queue.clear();
    for (final i in _images.values) {
      i?.dispose();
    }
    _images.clear();
    super.dispose();
  }
}

class HdMenuPainter extends CustomPainter {
  HdMenuPainter(this.run, this.media, {super.repaint});
  final HdRuntime run;
  final HdMedia media;
  static const screen = Size(1920, 1080);

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..clipRect(Offset.zero & size)
      ..scale(size.width / screen.width, size.height / screen.height);
    final layers = [
      for (final a in run.apps)
        if (a.ready && a.page != null) (a, a.page!.boxes(media.natural)),
    ];
    // A hole shows the film through all that's behind it here.
    final holes = layers.any((l) => l.$2.any((b) => b.hole && b.shown));
    if (holes) canvas.saveLayer(Offset.zero & screen, Paint());
    for (final (a, boxes) in layers) {
      canvas
        ..save()
        ..translate(a.at.dx, a.at.dy)
        ..clipRect(Offset.zero & a.size);
      for (final b in boxes) {
        if (b.shown) _draw(canvas, a.page!, b);
      }
      canvas.restore();
    }
    if (holes) canvas.restore();
    canvas.restore();
  }

  void _draw(Canvas canvas, HdPage page, HdBox b) {
    if (b.hole) return canvas.drawRect(b.rect, Paint()..blendMode = BlendMode.clear);
    final c = b.color == null ? null : hdColor(b.color!);
    if (c != null && c.a > 0) canvas.drawRect(b.rect, Paint()..color = c.withValues(alpha: c.a * b.opacity));
    // The others it can turn into, for when it does.
    for (final u in page.images(b.node)) {
      if (u != b.image) media.image(u, soon: false);
    }
    final i = b.image == null ? null : media.image(b.image!);
    if (i != null) {
      final own = Size(i.width.toDouble(), i.height.toDouble());
      var to = own;
      if (b.fitWidth || b.fitHeight) {
        final w = b.fitWidth ? b.rect.width : own.width, h = b.fitHeight ? b.rect.height : own.height;
        to = Size(w, h);
        if (b.uniform && b.fitWidth && b.fitHeight) to = applyBoxFit(BoxFit.contain, own, b.rect.size).destination;
      }
      final at = Rect.fromLTWH(b.rect.left + (b.rect.width - to.width) * b.alignX, b.rect.top + (b.rect.height - to.height) * b.alignY, to.width, to.height);
      final clip = !b.rect.inflate(0.5).contains(at.topLeft) || at.right > b.rect.right + 0.5 || at.bottom > b.rect.bottom + 0.5;
      if (clip) {
        canvas
          ..save()
          ..clipRect(b.rect);
      }
      canvas.drawImageRect(
          i,
          Offset.zero & own,
          at,
          Paint()
            ..filterQuality = FilterQuality.medium
            ..color = Color.fromRGBO(0, 0, 0, b.opacity));
      if (clip) canvas.restore();
    }
    if (b.text case final String text) {
      final c = hdColor(b.textColor) ?? Colors.white;
      final t = TextPainter(
        text: TextSpan(
            text: text,
            style: TextStyle(
                color: c.withValues(alpha: c.a * b.opacity),
                fontSize: b.fontSize,
                height: 1.2,
                fontFamily: b.font == null || b.font!.isEmpty ? null : media.font(HdPage.resolve(b.node, b.font!.split(',').first)))),
        textDirection: TextDirection.ltr,
        textAlign: switch (b.textAlign) { 'center' => TextAlign.center, 'end' || 'right' => TextAlign.right, _ => TextAlign.left },
      )..layout(minWidth: b.rect.width, maxWidth: b.rect.width < 1 ? double.infinity : b.rect.width);
      final spare = b.rect.height - t.height;
      t.paint(canvas, b.rect.topLeft + Offset(0, spare <= 0 ? 0 : switch (b.displayAlign) { 'center' => spare / 2, 'after' => spare, _ => 0 }));
      t.dispose();
    }
  }

  @override
  bool shouldRepaint(HdMenuPainter old) => old.run != run || old.media != media;
}
