import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../api.dart';
import '../posters.dart';

/// Whether a logo is so dark that it would be lost on BeamDisc's dark pages.
/// [rgba] is its picture, four bytes a dot.
@visibleForTesting
bool darkLogo(Uint8List rgba) {
  var light = 0, seen = 0, bright = 0;
  // Every fourth dot is plenty.
  for (var i = 0; i + 3 < rgba.length; i += 16) {
    if (rgba[i + 3] < 128) continue; // see-through
    // The strongest colour: a deep red or blue is left alone.
    final l = max(rgba[i], max(rgba[i + 1], rgba[i + 2]));
    light += l;
    seen++;
    if (l > 130) bright++;
  }
  return seen > 0 && light / seen < 60 && bright < seen * 0.08;
}

/// A film's logo. One drawn in black, for a white page, is shown in white.
class FilmLogo extends StatefulWidget {
  const FilmLogo(this.image,
      {super.key, required this.label, this.alignment = Alignment.center, this.fallback, this.frame});
  final ImageProvider image;

  /// The film's title, for screen readers.
  final String label;
  final Alignment alignment;

  /// Shown until the logo is there, and in its place if it can't be had.
  final Widget? fallback;

  /// What goes around the logo once it's there.
  final Widget Function(Widget logo)? frame;

  @override
  State<FilmLogo> createState() => _FilmLogoState();
}

class _FilmLogoState extends State<FilmLogo> {
  ImageStream? _stream;
  late final _listener = ImageStreamListener((info, _) => _loaded(info), onError: (_, __) {});
  bool _ready = false, _dark = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(FilmLogo old) {
    super.didUpdateWidget(old);
    if (old.image != widget.image) _resolve();
  }

  void _resolve() {
    final s = widget.image.resolve(createLocalImageConfiguration(context));
    if (s.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _ready = false;
    // Kept first: a picture already in memory calls back at once.
    _stream = s;
    s.addListener(_listener);
  }

  Future<void> _loaded(ImageInfo info) async {
    final from = _stream;
    ByteData? dots;
    try {
      dots = await info.image.toByteData();
    } on Exception {
      dots = null; // shown as it is
    } finally {
      info.dispose();
    }
    if (!mounted || from != _stream) return;
    setState(() {
      _dark = dots != null && darkLogo(dots.buffer.asUint8List());
      _ready = true;
    });
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready && widget.fallback != null) return widget.fallback!;
    final logo = AnimatedOpacity(
      opacity: _ready ? 1 : 0,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
      child: Image(
        image: widget.image,
        fit: BoxFit.contain,
        alignment: widget.alignment,
        filterQuality: FilterQuality.medium,
        semanticLabel: widget.label,
        color: _dark ? Colors.white : null,
        colorBlendMode: _dark ? BlendMode.srcIn : null,
        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
      ),
    );
    return widget.frame?.call(logo) ?? logo;
  }
}

/// What is playing, over the picture: the film's logo, or its title if it
/// has none. A set's disc or season is written by the logo.
class PlayingTitle extends StatelessWidget {
  const PlayingTitle(this.disc,
      {super.key, required this.style, required this.partStyle, required this.logoSize, this.maxLines = 1, this.centered = false});
  final Disc disc;
  final TextStyle style, partStyle;

  /// The most room the logo takes.
  final Size logoSize;
  final int maxLines;

  /// In the middle with the disc under it, rather than at the left with the
  /// disc after it.
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final title = Text(disc.playingTitle, maxLines: maxLines, overflow: TextOverflow.ellipsis, style: style);
    final logo = logoImage(disc.meta);
    if (logo == null) return title;
    return FilmLogo(
      logo,
      label: disc.displayTitle,
      alignment: centered ? Alignment.center : Alignment.centerLeft,
      fallback: title,
      frame: (logo) {
        final sized = ConstrainedBox(constraints: BoxConstraints.loose(logoSize), child: logo);
        final part = disc.playingPart;
        final note = part == null ? null : Text(part, maxLines: 1, overflow: TextOverflow.ellipsis, style: partStyle);
        return centered
            ? Center(
                heightFactor: 1,
                child: Column(mainAxisSize: MainAxisSize.min, spacing: 12, children: [sized, if (note != null) note]),
              )
            : Row(mainAxisSize: MainAxisSize.min, spacing: 14, children: [
                Flexible(flex: 3, child: sized),
                if (note != null) Flexible(child: note),
              ]);
      },
    );
  }
}

/// The picture printed on a disc, cut round.
class DiscArt extends StatelessWidget {
  const DiscArt(this.image, {super.key});
  final ImageProvider image;

  @override
  Widget build(BuildContext context) => AspectRatio(
        aspectRatio: 1,
        child: Image(
          image: image,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          semanticLabel: 'The disc',
          frameBuilder: (_, child, frame, sync) => AnimatedOpacity(
            opacity: frame == null ? 0 : 1,
            duration: sync ? Duration.zero : const Duration(milliseconds: 300),
            curve: Curves.easeOut,
            child: DecoratedBox(
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [BoxShadow(color: Colors.black54, blurRadius: 18, offset: Offset(0, 6))],
              ),
              child: ClipOval(child: child),
            ),
          ),
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
      );
}

/// A title's logo with the picture of its disc under it (or beside it, in a
/// [row]), whichever of them there are. Nothing when there's neither.
class TitleArt extends StatelessWidget {
  const TitleArt({super.key, required this.disc, required this.of, this.row = false});

  /// The disc whose information heads the page, for the logo...
  final Disc disc;

  /// ...and the one whose own picture is shown.
  final Disc of;
  final bool row;

  static bool has(Disc disc, Disc of) => logoImage(disc.meta) != null || discArtImage(of.meta) != null;

  @override
  Widget build(BuildContext context) {
    final logo = logoImage(disc.meta), art = discArtImage(of.meta);
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth;
      final parts = [
        if (logo != null)
          ConstrainedBox(
            constraints: row
                ? BoxConstraints(maxWidth: w * 0.6, maxHeight: 84)
                // Tall logos as much as wide ones leave room for the disc.
                : BoxConstraints(maxWidth: w, maxHeight: w * 0.6),
            child: FilmLogo(logo, label: disc.displayTitle),
          ),
        if (art != null) SizedBox(width: row ? 84 : w * 0.72, child: DiscArt(art)),
      ];
      return row
          ? Row(mainAxisSize: MainAxisSize.min, spacing: 24, children: parts)
          : Column(mainAxisSize: MainAxisSize.min, spacing: w * 0.1, children: parts);
    });
  }
}
