import 'dart:ui';

import 'package:flutter/material.dart';

import '../window.dart';

/// A list to pick from that opens at its button, over the film: see-through
/// and blurred, like the TV layout's side menu.
class GlassMenuButton<T> extends StatelessWidget {
  const GlassMenuButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.items,
    required this.row,
    required this.selected,
    required this.onSelected,
    this.enabled = true,
    this.iconSize = 24,
  });

  final Widget icon;
  final String tooltip;
  final List<T> items;
  final Widget Function(T) row;
  final bool Function(T) selected;
  final void Function(T) onSelected;
  final bool enabled;
  final double iconSize;

  @override
  Widget build(BuildContext context) => PopupMenuButton<T>(
        tooltip: tooltip,
        enabled: enabled,
        iconSize: iconSize,
        icon: icon,
        color: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        menuPadding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 112, maxWidth: 420),
        onSelected: onSelected,
        itemBuilder: (_) => [_GlassList<T>(items: items, row: row, selected: selected)],
      );
}

/// The whole list, as the menu's only entry: the glass is one piece behind it.
class _GlassList<T> extends PopupMenuEntry<T> {
  const _GlassList({required this.items, required this.row, required this.selected});
  final List<T> items;
  final Widget Function(T) row;
  final bool Function(T) selected;

  @override
  double get height => items.length * kMinInteractiveDimension;
  @override
  bool represents(T? value) => false;
  @override
  State<_GlassList<T>> createState() => _GlassListState<T>();
}

class _GlassListState<T> extends State<_GlassList<T>> {
  final _chosen = GlobalKey();

  @override
  void initState() {
    super.initState();
    // Long lists open at what's chosen now.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _chosen.currentContext;
      if (c != null) Scrollable.ensureVisible(c, alignment: 0.5);
    });
  }

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(12);
    final chosen = widget.items.indexWhere(widget.selected);
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        enabled: !AppWindow.videoUnder,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: AppWindow.videoUnder ? 0.78 : 0.42),
            border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
            borderRadius: radius,
          ),
          child: ConstrainedBox(
            // The menu keeps 8 pixels from the window's edges.
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height - 16 - MediaQuery.paddingOf(context).vertical),
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final (i, t) in widget.items.indexed)
                  CheckedPopupMenuItem<T>(
                    key: i == chosen ? _chosen : null,
                    value: t,
                    checked: i == chosen,
                    child: widget.row(t),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
