// Posters: the film database's, or the user's own picture, which is kept by
// the server (server/src/art.rs).

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'api.dart';
import 'metadata/fanart.dart';
import 'metadata/tmdb.dart';
import 'titles.dart';

/// The poster to show for [m], or null if it has none. [size] is the film
/// database's name for the width wanted.
ImageProvider? posterImage(DiscMeta m, {required String size, int? cacheWidth}) {
  if (_ownPicture(m, Picture.poster, cacheWidth ?? 800) case final own?) return own;
  return m.poster == null
      ? null
      : ResizeImage.resizeIfNeeded(cacheWidth, null, NetworkImage(tmdbImage(m.poster!, size: size)));
}

/// A whole show's poster; until it's known, its season's.
ImageProvider? showPosterImage(DiscMeta m, {required String size, int? cacheWidth}) =>
    _ownPicture(m, Picture.showPoster, cacheWidth ?? 800) ??
    (m.showPoster == null
        ? posterImage(m, size: size, cacheWidth: cacheWidth)
        : ResizeImage.resizeIfNeeded(cacheWidth, null, NetworkImage(tmdbImage(m.showPoster!, size: size))));

/// The poster for [g]: a show's own, or the film's or season's.
ImageProvider? titlePoster(TitleGroup g, {required String size, int? cacheWidth}) => g.wholeShow
    ? showPosterImage(g.showPosterDisc.meta, size: size, cacheWidth: cacheWidth)
    : posterImage(g.meta, size: size, cacheWidth: cacheWidth);

/// The film's logo, or null if it has none.
ImageProvider? logoImage(DiscMeta m) =>
    _ownPicture(m, Picture.logo, 800) ??
    (m.logo != null
        ? NetworkImage(tmdbImage(m.logo!, size: 'w500'))
        : m.fanartLogo != null
            ? NetworkImage(fanartImage(m.fanartLogo!))
            : null);

/// The picture of the disc itself, or null if it has none.
ImageProvider? discArtImage(DiscMeta m) =>
    _ownPicture(m, Picture.discArt, 800) ??
    (m.discArt == null ? null : ResizeImage(NetworkImage(fanartImage(m.discArt!)), width: 640));

/// The picture shown now for [m].
ImageProvider? shownPicture(Picture p, DiscMeta m) => switch (p) {
      Picture.poster => posterImage(m, size: 'w500'),
      Picture.showPoster => showPosterImage(m, size: 'w500'),
      Picture.logo => logoImage(m),
      Picture.discArt => discArtImage(m),
    };

/// A picture the user chose, or one kept beside the disc. It can be much larger than its place on
/// screen, so it's read [width] dots wide.
ImageProvider? _ownPicture(DiscMeta m, Picture p, int width) {
  final name = m.own(p) ?? m.local(p);
  final api = BeamDiscApi.current;
  return name == null || api == null
      ? null
      : ResizeImage(NetworkImage(api.artUrl(name), headers: api.authHeaders), width: width);
}

class PosterException implements Exception {
  PosterException(this.message);
  final String message;
}

const _maxDownload = 40 * 1024 * 1024;
const _notAPicture = "That isn't a picture BeamDisc can read. JPEG, PNG, WebP, GIF and BMP all work.";

/// Fetch a picture from an address the user gave.
Future<Uint8List> fetchPicture(String address) async {
  var s = address.trim();
  if (!s.contains('://')) s = 'https://$s';
  final u = Uri.tryParse(s);
  if (u == null || (u.scheme != 'http' && u.scheme != 'https') || u.host.isEmpty) {
    throw PosterException("That doesn't look like a web address.");
  }
  final http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = 'BeamDisc';
  try {
    return await () async {
      final res = await (await http.getUrl(u)).close();
      if (res.statusCode != 200) {
        throw PosterException('The website refused to send the picture (error ${res.statusCode}).');
      }
      if (res.headers.contentType?.mimeType == 'text/html') {
        throw PosterException('That address is a web page. Copy the address of the picture itself.');
      }
      final out = BytesBuilder(copy: false);
      await for (final part in res) {
        out.add(part);
        if (out.length > _maxDownload) throw PosterException('That picture is too large.');
      }
      return out.takeBytes();
    }()
        .timeout(const Duration(seconds: 40));
  } on PosterException {
    rethrow;
  } on TimeoutException {
    throw PosterException('The website took too long to answer.');
  } on Exception {
    throw PosterException("Couldn't reach that address.");
  } finally {
    http.close(force: true);
  }
}

/// Check that [data] is a picture, and make it smaller if it's far larger
/// than a poster is ever shown.
Future<Uint8List> preparePicture(Uint8List data) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? d;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(data);
    d = await ui.ImageDescriptor.encoded(buffer);
    if (d.width < 1 || d.height < 1 || d.width * d.height > 200 * 1000 * 1000) throw PosterException(_notAPicture);
    final large = data.length > 4 * 1024 * 1024 || d.width > 2000 || d.height > 3000;
    final width = d.width > 1000 ? 1000 : d.width;
    final codec = await d.instantiateCodec(targetWidth: large ? width : null);
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    // A format only this device can read becomes one they all can.
    final png = large || !_common(data) ? await image.toByteData(format: ui.ImageByteFormat.png) : null;
    image.dispose();
    return png?.buffer.asUint8List() ?? data;
  } on PosterException {
    rethrow;
  } on Exception {
    throw PosterException(_notAPicture);
  } finally {
    d?.dispose();
    buffer?.dispose();
  }
}

/// The formats the server takes, by their first bytes (server/src/art.rs).
bool _common(Uint8List b) {
  bool at(int i, List<int> want) {
    if (b.length < i + want.length) return false;
    for (var k = 0; k < want.length; k++) {
      if (b[i + k] != want[k]) return false;
    }
    return true;
  }

  return at(0, const [0xFF, 0xD8, 0xFF]) ||
      at(0, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) ||
      at(0, 'GIF87a'.codeUnits) ||
      at(0, 'GIF89a'.codeUnits) ||
      (at(0, 'RIFF'.codeUnits) && at(8, 'WEBP'.codeUnits)) ||
      (at(0, 'BM'.codeUnits) && at(6, const [0, 0, 0, 0]));
}
