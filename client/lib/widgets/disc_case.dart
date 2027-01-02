import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../input/focus_glow.dart';
import '../api.dart';
import '../posters.dart';
import '../titles.dart';

/// A film or show on the shelf, drawn as a case: blue for Blu-ray, black for
/// DVD, with the format banner across the top and the poster (when known) as
/// its cover. One case however many discs it has; a badge says how many. A
/// tick in the corner once every disc has been watched.
///
/// With [caption] the case is all poster, and the title, its formats and
/// the year are written underneath.
class DiscCase extends StatefulWidget {
  const DiscCase(
      {super.key, required this.title, required this.onPlay, this.onOptions, this.autofocus = false, this.focusScale = 1.04,
      this.caption = false,
      this.name,
      this.note,
      this.captionSize = 13});
  final TitleGroup title;

  /// How much the case grows when focused or hovered (more on a TV, seen
  /// from across the room).
  final double focusScale;

  /// Tap, click or OK: open the title.
  final VoidCallback onPlay;

  /// Right-click, long-press or the remote's menu key: a menu of actions.
  /// Gets the position to show a menu at.
  final void Function(Offset globalPosition)? onOptions;
  final bool autofocus;
  final bool caption;

  /// Under the case, in place of the title and the year (for a season).
  final String? name;
  final String? note;

  /// The caption's text size (larger on a TV); its tags follow.
  final double captionSize;

  /// How tall the caption under a poster is, at the user's text size.
  static double captionHeight(BuildContext context, {double size = 13}) =>
      10 + MediaQuery.textScalerOf(context).scale(size) * _titleLine * 2 + 5 + size * _tagRow;

  static const _titleLine = 1.25, _tagRow = 1.55;

  @override
  State<DiscCase> createState() => _DiscCaseState();
}

class _DiscCaseState extends State<DiscCase> {
  bool _focused = false;
  bool _hovered = false;

  static Color _caseColor(DiscKind k) => switch (k) {
        DiscKind.bluray => const Color(0xFF0B3D91),
        DiscKind.uhd => const Color(0xFF241046),
        DiscKind.dvdAudio => const Color(0xFF3A2A12),
        DiscKind.vcd => const Color(0xFF0E2F2C),
        DiscKind.hddvd => const Color(0xFF4A0F14),
        _ => const Color(0xFF16181D),
      };

  static Color _bannerColor(DiscKind k) => switch (k) {
        DiscKind.bluray => const Color(0xFF1E6AE0),
        DiscKind.uhd => uhdPurple,
        DiscKind.dvdAudio => const Color(0xFFC58B2A),
        DiscKind.vcd => vcdTeal,
        DiscKind.hddvd => hdDvdRed,
        _ => const Color(0xFF2D3038),
      };

  @override
  Widget build(BuildContext context) {
    final d = widget.title;
    final t = Theme.of(context);
    final lit = _focused || _hovered;
    return FocusableActionDetector(
      autofocus: widget.autofocus,
      onShowFocusHighlight: (v) => setState(() => _focused = v),
      onShowHoverHighlight: (v) => setState(() => _hovered = v),
      mouseCursor: SystemMouseCursors.click,
      shortcuts: const {SingleActivator(LogicalKeyboardKey.contextMenu): _OptionsIntent()},
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
          widget.onPlay();
          return null;
        }),
        _OptionsIntent: CallbackAction<_OptionsIntent>(onInvoke: (_) {
          final box = context.findRenderObject() as RenderBox?;
          if (box != null) widget.onOptions?.call(box.localToGlobal(box.size.center(Offset.zero)));
          return null;
        }),
      },
      child: GestureDetector(
        onTap: widget.onPlay,
        onSecondaryTapUp: widget.onOptions == null ? null : (e) => widget.onOptions!(e.globalPosition),
        onLongPressStart: widget.onOptions == null ? null : (e) => widget.onOptions!(e.globalPosition),
        child: AnimatedScale(
          scale: lit ? widget.focusScale : 1,
          duration: const Duration(milliseconds: 120),
          child: !widget.caption
              ? GlowHere(radius: 8, child: _case(d, t, lit))
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(child: GlowHere(radius: 8, child: _case(d, t, lit))),
                  SizedBox(height: DiscCase.captionHeight(context, size: widget.captionSize), child: _caption(d, lit)),
                ]),
        ),
      ),
    );
  }

  Widget _case(TitleGroup d, ThemeData t, bool lit) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        decoration: BoxDecoration(
          color: _caseColor(d.kind),
          borderRadius: BorderRadius.circular(8),
          boxShadow: [
            BoxShadow(color: Colors.black.withValues(alpha: 0.5), blurRadius: lit ? 18 : 6, offset: const Offset(0, 4)),
          ],
        ),
        // Drawn over the poster, so its corners don't cover the ring.
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          // (What a remote is on has FocusGlow's frame around it.)
          border: Border.all(color: Colors.white.withValues(alpha: lit ? 0.35 : 0.08)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!widget.caption) _banner(d),
            Expanded(
                child: switch (titlePoster(d, size: 'w342', cacheWidth: 342)) {
              final poster? => _cover(d, poster, lit),
              null => _plain(d, t, lit),
            }),
          ],
        ),
      );

  /// "DVD", "BLU-RAY", or both, and whether it's encrypted. Shrunk to fit a
  /// narrow case rather than cut off.
  Widget _banner(TitleGroup d) => Container(
        color: d.encrypted ? const Color(0xFF7A3B12) : _bannerColor(d.kind),
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 6),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text([d.formats.map((f) => f.$1.label).join(' + '), if (d.encrypted) 'ENCRYPTED'].join(' · '),
              maxLines: 1,
              style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 2, fontSize: 12, color: Colors.white)),
        ),
      );

  Widget _caption(TitleGroup d, bool lit) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 10, 2, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.name ?? d.displayTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: lit ? Colors.white : Colors.white.withValues(alpha: 0.87),
                  fontSize: widget.captionSize,
                  height: DiscCase._titleLine,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 5),
          SizedBox(
            height: widget.captionSize * DiscCase._tagRow,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(children: [
                for (final (kind, encrypted) in d.formats)
                  Padding(padding: const EdgeInsets.only(right: 5), child: FormatTag(kind, encrypted: encrypted, size: widget.captionSize * 0.85)),
                if ((widget.note ?? d.meta.year?.toString()) case final note?)
                  Text(note, style: TextStyle(color: Colors.white54, fontSize: widget.captionSize * 0.92)),
              ]),
            ),
          ),
        ]),
      );

  /// The poster, with the title under it in case the art is still loading
  /// or can't be fetched.
  Widget _cover(TitleGroup d, ImageProvider poster, bool lit) => Stack(fit: StackFit.expand, children: [
        _plain(d, Theme.of(context), lit),
        Image(
          image: poster,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          frameBuilder: (_, child, frame, sync) => AnimatedOpacity(
            opacity: frame == null ? 0 : 1,
            duration: sync ? Duration.zero : const Duration(milliseconds: 250),
            child: child,
          ),
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
        ..._marks(d),
      ]);

  Widget _plain(TitleGroup d, ThemeData t, bool lit) => Stack(fit: StackFit.expand, children: [
        Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      children: [
                        Expanded(
                          child: Center(
                            child: Icon(d.encrypted ? Icons.lock_outline : Icons.album,
                                size: 64, color: Colors.white.withValues(alpha: lit ? 0.6 : 0.25)),
                          ),
                        ),
                        if (!widget.caption)
                        Text(d.displayTitle,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: t.textTheme.titleSmall?.copyWith(color: Colors.white, height: 1.2)),
                        if (!widget.caption) const SizedBox(height: 6),
                        if (!widget.caption)
                        Text(_subtitle(d),
                            textAlign: TextAlign.center,
                            style: t.textTheme.labelSmall?.copyWith(color: Colors.white54)),
                      ],
                    ),
        ),
        if (titlePoster(d, size: 'w342', cacheWidth: 342) == null) ..._marks(d),
      ]);

  /// How many discs or seasons; a green tick once all watched; how far in
  /// the user is while they're part way through a disc.
  static List<Widget> _marks(TitleGroup d) {
    final r = d.resumeDisc?.meta.resume;
    final count = d.countLabel;
    return [
      if (count != null) Positioned(left: 6, top: 6, child: _SetBadge(count)),
      if (d.watched) const Positioned(top: 6, right: 6, child: _WatchedTick()),
      if (!d.watched && r != null)
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: LinearProgressIndicator(
            value: r.fraction,
            minHeight: 5,
            color: const Color(0xFFE53935),
            backgroundColor: Colors.black54,
          ),
        ),
    ];
  }

  static String _subtitle(TitleGroup g) {
    final year = g.meta.year;
    if (year != null) return '$year';
    if (g.multi) return '${g.discs.length} discs';
    final d = g.lead;
    final src = d.isFolder ? 'Folder' : 'ISO';
    final size = d.size;
    if (size == null) return src;
    return '$src · ${(size / 1e9).toStringAsFixed(1)} GB';
  }
}

/// The colour of 4K Ultra HD discs.
const uhdPurple = Color(0xFF7C3AED);
const vcdTeal = Color(0xFF0F766E);
const hdDvdRed = Color(0xFFB0202E);

/// A disc's format as a small tag: purple for 4K, blue for Blu-ray, grey for DVD. Orange
/// with a lock when it's still encrypted, so it can't be played.
class FormatTag extends StatelessWidget {
  const FormatTag(this.kind, {super.key, this.encrypted = false, this.size = 11});
  final DiscKind kind;
  final bool encrypted;

  /// Text size; the tag grows with it.
  final double size;

  @override
  Widget build(BuildContext context) {
    final tag = Container(
      padding: EdgeInsets.symmetric(horizontal: size * 0.55, vertical: size * 0.2),
      decoration: BoxDecoration(
        color: encrypted
            ? const Color(0xFFB45309)
            : switch (kind) {
                DiscKind.uhd => uhdPurple,
                DiscKind.bluray => const Color(0xFF1E6AE0),
                DiscKind.vcd => vcdTeal,
                DiscKind.hddvd => hdDvdRed,
                _ => const Color(0xFF454954),
              },
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (encrypted)
          Padding(
            padding: EdgeInsets.only(right: size * 0.25),
            child: Icon(Icons.lock, size: size * 1.1, color: Colors.white),
          ),
        Text(kind.plainName,
            textScaler: TextScaler.noScaling,
            style: TextStyle(color: Colors.white, fontSize: size, fontWeight: FontWeight.w700, letterSpacing: 0.3)),
      ]),
    );
    if (!encrypted) return tag;
    return Tooltip(message: '${kind.plainName}, still encrypted: it can\'t be played', child: tag);
  }
}

/// "2 DISCS" or "3 SEASONS" on a case.
class _SetBadge extends StatelessWidget {
  const _SetBadge(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.78),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: Colors.white30),
        ),
        child: Text(label,
            style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.8)),
      );
}

/// The colour of the watched tick, on the shelf and the disc page.
const watchedGreen = Color(0xFF2EAD4B);

class _WatchedTick extends StatelessWidget {
  const _WatchedTick();

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(4),
        decoration: const BoxDecoration(
          color: watchedGreen,
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: Colors.black54, blurRadius: 4)],
        ),
        child: const Icon(Icons.check, size: 16, color: Colors.white, weight: 700),
      );
}

class _OptionsIntent extends Intent {
  const _OptionsIntent();
}
