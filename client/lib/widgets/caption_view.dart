import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../captions.dart';

/// Closed captions over the picture this fills, where the disc puts them:
/// inside the middle 80%, never off the edge or over each other.
class CaptionView extends StatelessWidget {
  const CaptionView({super.key, required this.rows, required this.style, this.gridRows = 15, this.wide = false});
  final List<CaptionRow> rows;
  final CaptionStyle style;

  /// Rows of captions the picture is tall: 15, less for a preview.
  final int gridRows;

  /// Use the whole width rather than a 4:3 picture's.
  final bool wide;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final h = c.maxHeight * 0.8;
        // On a widescreen picture the 32 columns keep to its 4:3 middle, as
        // on a TV. Large letters may use more of it.
        final w = (wide ? c.maxWidth : math.min(c.maxWidth, c.maxHeight * 4 / 3)) * 0.8;
        final safe = Rect.fromCenter(center: Offset(c.maxWidth / 2, c.maxHeight / 2), width: w, height: h);
        final room = Rect.fromCenter(
            center: safe.center, width: style.size > 1 ? c.maxWidth * 0.8 : w, height: h);
        return CustomMultiChildLayout(
          delegate: _Places(captionBlocks(rows), safe, room, gridRows),
          children: [
            for (final (i, b) in captionBlocks(rows).indexed)
              LayoutId(id: i, child: _Block(rows: b, style: style, letter: h / gridRows * 0.8 * style.size)),
          ],
        );
      });
}

class _Places extends MultiChildLayoutDelegate {
  _Places(this.blocks, this.safe, this.room, this.gridRows);
  final List<List<CaptionRow>> blocks;
  final Rect safe, room;
  final int gridRows;

  @override
  void performLayout(Size size) {
    final cw = safe.width / 32, ch = safe.height / gridRows;
    final put = <Rect>[];
    for (final (i, b) in blocks.indexed) {
      // Several at once share the height, so that none covers another.
      final s = layoutChild(i, BoxConstraints(maxWidth: room.width, maxHeight: room.height / blocks.length));
      final from = b.map((r) => r.column).reduce(math.min), to = b.map((r) => r.end).reduce(math.max);
      final middle = (from + to) / 2;
      final x = (middle - 16).abs() <= 3
          ? safe.left + middle * cw - s.width / 2
          : middle < 16
              ? safe.left + from * cw
              : safe.left + to * cw - s.width;
      final top = safe.top + b.first.row * ch, bottom = safe.top + (b.last.row + 1) * ch;
      // Low ones grow upwards, high ones down.
      final y = (top + bottom) / 2 > safe.center.dy ? bottom - s.height : top;
      put.add(Rect.fromLTWH(x.clamp(room.left, math.max(room.left, room.right - s.width)),
          y.clamp(room.top, math.max(room.top, room.bottom - s.height)), s.width, s.height));
    }
    // Grown into each other: move them apart, down and then back up.
    for (var i = 1; i < put.length; i++) {
      if (put[i].top < put[i - 1].bottom) put[i] = put[i].translate(0, put[i - 1].bottom - put[i].top);
    }
    var floor = room.bottom;
    for (var i = put.length - 1; i >= 0; i--) {
      if (put[i].bottom > floor) put[i] = put[i].translate(0, floor - put[i].bottom);
      floor = put[i].top;
      positionChild(i, put[i].topLeft);
    }
  }

  @override
  bool shouldRelayout(_Places old) => true;
}

class _Block extends StatelessWidget {
  const _Block({required this.rows, required this.style, required this.letter});
  final List<CaptionRow> rows;
  final CaptionStyle style;
  final double letter;

  @override
  Widget build(BuildContext context) {
    final first = rows.first;
    double middle(CaptionRow r) => (r.column + r.end) / 2;
    final centred = rows.length == 1 || rows.every((r) => (middle(r) - middle(first)).abs() <= 1);
    final from = rows.map((r) => r.column).reduce(math.min);
    final window = style.window.color.withValues(alpha: style.windowOpacity.value);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Container(
        color: style.windowOpacity == CaptionOpacity.none ? null : window,
        padding: style.windowOpacity == CaptionOpacity.none ? null : EdgeInsets.all(letter * 0.35),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: centred ? CrossAxisAlignment.center : CrossAxisAlignment.start,
          children: [
            for (final r in rows)
              Padding(
                padding: EdgeInsets.only(left: centred ? 0 : (r.column - from) * letter * 0.6),
                child: CustomPaint(
                  painter: _Flat((style.background?.color ?? Color(r.background))
                      .withValues(alpha: style.backgroundOpacity.value)),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: letter * 0.3),
                    child: Text.rich(
                      TextSpan(children: [for (final run in r.runs) TextSpan(text: run.text, style: _letters(run))]),
                      textAlign: centred ? TextAlign.center : TextAlign.start,
                      textScaler: TextScaler.noScaling,
                      strutStyle: StrutStyle(fontSize: letter, height: 1.25, forceStrutHeight: true),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  TextStyle _letters(CaptionRun run) {
    final fill = style.text?.color ?? Color(run.color);
    // Edges have to show against the letters: light ones around dark letters.
    final dark = fill.computeLuminance() < 0.05;
    final edge = dark ? Colors.white : Colors.black;
    final step = letter * 0.05;
    const light = Color(0xFFB8B8B8), shade = Color(0xFF202020);
    final shadows = switch (style.edge) {
      CaptionEdge.none => const <Shadow>[],
      CaptionEdge.uniform => [
          for (var a = 0; a < 8; a++) Shadow(color: edge, offset: Offset.fromDirection(a * math.pi / 4, step)),
        ],
      CaptionEdge.dropShadow => [
          Shadow(color: edge, offset: Offset(step * 1.6, step * 1.6), blurRadius: step * 0.6),
        ],
      CaptionEdge.raised => [
          Shadow(color: light, offset: Offset(-step, -step)),
          Shadow(color: shade, offset: Offset(step, step)),
        ],
      CaptionEdge.depressed => [
          Shadow(color: shade, offset: Offset(-step, -step)),
          Shadow(color: light, offset: Offset(step, step)),
        ],
    };
    return TextStyle(
      fontFamily: style.font.family,
      // The music note, which most of these fonts lack.
      fontFamilyFallback: const ['CaptionMono'],
      fontSize: letter,
      height: 1.25,
      letterSpacing: 0,
      fontWeight: FontWeight.normal,
      fontStyle: run.italic ? FontStyle.italic : FontStyle.normal,
      decoration: run.underline ? TextDecoration.underline : TextDecoration.none,
      decorationColor: fill,
      color: fill.withValues(alpha: style.textOpacity.value),
      shadows: shadows,
    );
  }
}

/// A plain box with hard edges: soft ones left a thin line between rows.
class _Flat extends CustomPainter {
  _Flat(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..color = color
        ..isAntiAlias = false);

  @override
  bool shouldRepaint(_Flat old) => old.color != color;
}

/// All the choices, with what they look like. [preview] is left out over a
/// film whose own captions show it.
class CaptionStyleEditor extends StatelessWidget {
  const CaptionStyleEditor({super.key, required this.style, required this.onChanged, this.preview = true, this.autofocus = false});
  final CaptionStyle style;
  final ValueChanged<CaptionStyle> onChanged;
  final bool preview;

  /// Start on the first choice, the size.
  final bool autofocus;

  static const sample = [
    CaptionRow(2, 4, [CaptionRun('This is how captions')]),
    CaptionRow(3, 4, [CaptionRun('will look. '), CaptionRun('♪ La la la ♪', italic: true)]),
  ];

  @override
  Widget build(BuildContext context) {
    Widget colors(String label, CaptionColor? now, void Function(CaptionColor?) pick, {bool own = true}) =>
        _Pick<CaptionColor?>(
          label: label,
          value: now,
          items: [if (own) null, ...CaptionColor.values],
          text: (c) => c?.label ?? 'As captioned',
          swatch: (c) => c?.color,
          onChanged: pick,
        );
    Widget opacity(String label, CaptionOpacity now, void Function(CaptionOpacity) pick, {bool none = true}) =>
        _Pick<CaptionOpacity>(
          label: label,
          value: now,
          items: [
            CaptionOpacity.solid,
            CaptionOpacity.translucent,
            if (none) CaptionOpacity.none,
          ],
          text: (o) => o.label,
          onChanged: pick,
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (preview)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Container(
              height: 170,
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF5B7A9A), Color(0xFFB09A74), Color(0xFF3E4650)],
                ),
              ),
              child: CaptionView(rows: sample, style: style, gridRows: 5, wide: true),
            ),
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        child: Row(children: [
          const SizedBox(width: 72, child: Text('Size')),
          Expanded(
            child: Slider(
              autofocus: autofocus,
              value: style.size,
              min: 0.5,
              max: 2,
              divisions: 15,
              onChanged: (v) => onChanged(style.copyWith(size: (v * 10).round() / 10)),
            ),
          ),
          SizedBox(width: 56, child: Text('${(style.size * 100).round()}%', textAlign: TextAlign.end)),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: LayoutBuilder(builder: (context, c) {
          final two = c.maxWidth >= 420;
          return Wrap(spacing: 12, runSpacing: 12, children: [
            for (final w in [
              _Pick<CaptionFont>(
                label: 'Font',
                value: style.font,
                items: CaptionFont.values,
                text: (f) => f.label,
                family: (f) => f.family,
                onChanged: (f) => onChanged(style.copyWith(font: f)),
              ),
              _Pick<CaptionEdge>(
                label: 'Letter edges',
                value: style.edge,
                items: CaptionEdge.values,
                text: (e) => e.label,
                onChanged: (e) => onChanged(style.copyWith(edge: e)),
              ),
              colors('Text colour', style.text, (v) => onChanged(style.copyWith(text: () => v))),
              opacity('Text opacity', style.textOpacity, (v) => onChanged(style.copyWith(textOpacity: v)), none: false),
              colors('Background colour', style.background, (v) => onChanged(style.copyWith(background: () => v))),
              opacity('Background opacity', style.backgroundOpacity,
                  (v) => onChanged(style.copyWith(backgroundOpacity: v))),
              colors('Window colour', style.window, (v) => onChanged(style.copyWith(window: v)), own: false),
              opacity('Window opacity', style.windowOpacity, (v) => onChanged(style.copyWith(windowOpacity: v))),
            ])
              SizedBox(width: two ? (c.maxWidth - 12) / 2 : c.maxWidth, child: w),
          ]);
        }),
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 16, 8),
          child: TextButton.icon(
            onPressed: style == const CaptionStyle() ? null : () => onChanged(const CaptionStyle()),
            icon: const Icon(Icons.restart_alt),
            label: const Text('Standard look'),
          ),
        ),
      ),
    ]);
  }
}

class _Pick<T> extends StatelessWidget {
  const _Pick(
      {required this.label,
      required this.value,
      required this.items,
      required this.text,
      required this.onChanged,
      this.swatch,
      this.family});
  final String label;
  final T value;
  final List<T> items;
  final String Function(T) text;
  final ValueChanged<T> onChanged;
  final Color? Function(T)? swatch;
  final String Function(T)? family;

  @override
  Widget build(BuildContext context) => InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: value,
            isExpanded: true,
            items: [
              for (final v in items)
                DropdownMenuItem(
                  value: v,
                  child: Row(children: [
                    if (swatch?.call(v) case final c?) ...[
                      Container(
                        width: 18,
                        height: 18,
                        margin: const EdgeInsets.only(right: 8),
                        decoration: BoxDecoration(
                            shape: BoxShape.circle, color: c, border: Border.all(color: Colors.white38)),
                      ),
                    ],
                    Flexible(
                        child: Text(text(v),
                            overflow: TextOverflow.ellipsis, style: TextStyle(fontFamily: family?.call(v)))),
                  ]),
                ),
            ],
            onChanged: (v) => onChanged(v as T),
          ),
        ),
      );
}
