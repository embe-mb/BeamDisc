import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../metadata/tmdb.dart';

/// A disc on the shelf, drawn as a case: blue for Blu-ray, black for DVD,
/// with the format banner across the top and the film's poster (when
/// known) as its cover. A tick in the corner once it's been watched.
class DiscCase extends StatefulWidget {
  const DiscCase(
      {super.key, required this.disc, required this.onPlay, this.onOptions, this.autofocus = false, this.focusScale = 1.04});
  final Disc disc;

  /// How much the case grows when focused or hovered (more on a TV, seen
  /// from across the room).
  final double focusScale;

  /// Tap, click or OK: open the disc.
  final VoidCallback onPlay;

  /// Right-click, long-press or the remote's menu key: a menu of actions.
  /// Gets the position to show a menu at.
  final void Function(Offset globalPosition)? onOptions;
  final bool autofocus;

  @override
  State<DiscCase> createState() => _DiscCaseState();
}

class _DiscCaseState extends State<DiscCase> {
  bool _focused = false;
  bool _hovered = false;

  static Color _caseColor(DiscKind k) => switch (k) {
        DiscKind.bluray => const Color(0xFF0B3D91),
        DiscKind.dvdAudio => const Color(0xFF3A2A12),
        _ => const Color(0xFF16181D),
      };

  static Color _bannerColor(DiscKind k) => switch (k) {
        DiscKind.bluray => const Color(0xFF1E6AE0),
        DiscKind.dvdAudio => const Color(0xFFC58B2A),
        _ => const Color(0xFF2D3038),
      };

  @override
  Widget build(BuildContext context) {
    final d = widget.disc;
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
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            decoration: BoxDecoration(
              color: _caseColor(d.kind),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: _focused ? t.colorScheme.primary : Colors.white.withValues(alpha: lit ? 0.35 : 0.08),
                width: _focused ? 3 : 1,
              ),
              boxShadow: [
                BoxShadow(color: Colors.black.withValues(alpha: 0.5), blurRadius: lit ? 18 : 6, offset: const Offset(0, 4)),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  color: d.encrypted ? const Color(0xFF7A3B12) : _bannerColor(d.kind),
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Text(d.encrypted ? '${d.kind.label} · ENCRYPTED' : d.kind.label,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 2, fontSize: 12, color: Colors.white)),
                ),
                Expanded(
                  child: d.meta.poster != null ? _cover(d, lit) : _plain(d, t, lit),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The poster, with the title under it in case the art is still loading
  /// or can't be fetched.
  Widget _cover(Disc d, bool lit) => Stack(fit: StackFit.expand, children: [
        _plain(d, Theme.of(context), lit),
        Image.network(
          tmdbImage(d.meta.poster!, size: 'w342'),
          fit: BoxFit.cover,
          cacheWidth: 342,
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

  Widget _plain(Disc d, ThemeData t, bool lit) => Stack(fit: StackFit.expand, children: [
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
                        Text(d.displayTitle,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: t.textTheme.titleSmall?.copyWith(color: Colors.white, height: 1.2)),
                        const SizedBox(height: 6),
                        Text(_subtitle(d),
                            textAlign: TextAlign.center,
                            style: t.textTheme.labelSmall?.copyWith(color: Colors.white54)),
                      ],
                    ),
        ),
        if (d.meta.poster == null) ..._marks(d),
      ]);

  /// A green tick once watched; how far in the user is while they're part
  /// way through.
  static List<Widget> _marks(Disc d) {
    final r = d.meta.resume;
    return [
      if (d.meta.watched) const Positioned(top: 6, right: 6, child: _WatchedTick()),
      if (!d.meta.watched && r != null)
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

  static String _subtitle(Disc d) {
    final year = d.meta.year;
    if (year != null) return '$year';
    final src = d.isFolder ? 'Folder' : 'ISO';
    final size = d.size;
    if (size == null) return src;
    return '$src · ${(size / 1e9).toStringAsFixed(1)} GB';
  }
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
