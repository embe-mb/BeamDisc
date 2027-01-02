/// Closed captions: how they look, and what the disc sends.
///
/// The choices are those the FCC asks of a caption display for its viewers
/// (47 CFR 79.103(c)): colour, opacity, size, fonts, background, edges and
/// window, each free to override what the captions were made with. A DVD's
/// captions are the older line 21 kind (EIA-608): 15 rows of 32 letters,
/// inside the middle 80% of the picture.
library;

import 'dart:ui' show Color;

import 'package:shared_preferences/shared_preferences.dart';

/// The eight colours every caption display offers.
enum CaptionColor {
  white('White', 0xFFFFFFFF),
  black('Black', 0xFF000000),
  red('Red', 0xFFFF0000),
  green('Green', 0xFF00FF00),
  blue('Blue', 0xFF0000FF),
  yellow('Yellow', 0xFFFFFF00),
  magenta('Magenta', 0xFFFF00FF),
  cyan('Cyan', 0xFF00FFFF);

  const CaptionColor(this.label, this.argb);
  final String label;
  final int argb;
  Color get color => Color(argb);
}

enum CaptionOpacity {
  solid('Solid', 1),
  translucent('See-through', 0.5),
  none('None', 0);

  const CaptionOpacity(this.label, this.value);
  final String label;
  final double value;
}

enum CaptionFont {
  standard('Default', 'CaptionMono'),
  monoSerif('Typewriter', 'CaptionMonoSerif'),
  serif('Serif', 'CaptionSerif'),
  mono('Fixed width', 'CaptionMono'),
  sans('Sans serif', 'CaptionSans'),
  casual('Casual', 'CaptionCasual'),
  cursive('Cursive', 'CaptionCursive'),
  smallCaps('Small capitals', 'CaptionSmallCaps');

  const CaptionFont(this.label, this.family);
  final String label;
  final String family;
}

enum CaptionEdge {
  none('None'),
  raised('Raised'),
  depressed('Depressed'),
  uniform('Outline'),
  dropShadow('Drop shadow');

  const CaptionEdge(this.label);
  final String label;
}

/// The viewer's choices. A colour left null is the captions' own.
class CaptionStyle {
  const CaptionStyle({
    this.font = CaptionFont.standard,
    this.size = 1,
    this.text,
    this.textOpacity = CaptionOpacity.solid,
    this.edge = CaptionEdge.none,
    this.background,
    this.backgroundOpacity = CaptionOpacity.solid,
    this.window = CaptionColor.black,
    this.windowOpacity = CaptionOpacity.none,
  });

  final CaptionFont font;

  /// 0.5 to 2 times the usual size.
  final double size;
  final CaptionColor? text;
  final CaptionOpacity textOpacity; // solid or translucent
  final CaptionEdge edge;
  final CaptionColor? background;
  final CaptionOpacity backgroundOpacity;
  final CaptionColor window;
  final CaptionOpacity windowOpacity;

  CaptionStyle copyWith({
    CaptionFont? font,
    double? size,
    CaptionColor? Function()? text,
    CaptionOpacity? textOpacity,
    CaptionEdge? edge,
    CaptionColor? Function()? background,
    CaptionOpacity? backgroundOpacity,
    CaptionColor? window,
    CaptionOpacity? windowOpacity,
  }) =>
      CaptionStyle(
        font: font ?? this.font,
        size: size ?? this.size,
        text: text == null ? this.text : text(),
        textOpacity: textOpacity ?? this.textOpacity,
        edge: edge ?? this.edge,
        background: background == null ? this.background : background(),
        backgroundOpacity: backgroundOpacity ?? this.backgroundOpacity,
        window: window ?? this.window,
        windowOpacity: windowOpacity ?? this.windowOpacity,
      );

  List<Object?> get _all =>
      [font, size, text, textOpacity, edge, background, backgroundOpacity, window, windowOpacity];

  @override
  bool operator ==(Object other) {
    if (other is! CaptionStyle) return false;
    final a = _all, b = other._all;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(_all);

  static const _k = 'captions.';

  static Future<CaptionStyle> load() async {
    final p = await SharedPreferences.getInstance();
    T? pick<T extends Enum>(List<T> of, String key) => of.where((v) => v.name == p.getString('$_k$key')).firstOrNull;
    const d = CaptionStyle();
    final letters = pick(CaptionOpacity.values, 'textOpacity');
    return CaptionStyle(
      font: pick(CaptionFont.values, 'font') ?? d.font,
      size: (p.getDouble('${_k}size') ?? d.size).clamp(0.5, 2.0),
      text: pick(CaptionColor.values, 'text'),
      textOpacity: letters == null || letters == CaptionOpacity.none ? d.textOpacity : letters,
      edge: pick(CaptionEdge.values, 'edge') ?? d.edge,
      background: pick(CaptionColor.values, 'background'),
      backgroundOpacity: pick(CaptionOpacity.values, 'backgroundOpacity') ?? d.backgroundOpacity,
      window: pick(CaptionColor.values, 'window') ?? d.window,
      windowOpacity: pick(CaptionOpacity.values, 'windowOpacity') ?? d.windowOpacity,
    );
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    Future<void> put(String key, Enum? v) =>
        v == null ? p.remove('$_k$key') : p.setString('$_k$key', v.name);
    await put('font', font);
    await p.setDouble('${_k}size', size);
    await put('text', text);
    await put('textOpacity', textOpacity);
    await put('edge', edge);
    await put('background', background);
    await put('backgroundOpacity', backgroundOpacity);
    await put('window', window);
    await put('windowOpacity', windowOpacity);
  }
}

/// Letters of a row that look alike.
class CaptionRun {
  const CaptionRun(this.text, {this.color = 0xFFFFFFFF, this.italic = false, this.underline = false});
  final String text;
  final int color;
  final bool italic, underline;
}

/// One row of captions, where the disc puts it: row 0 to 14, column 0 to 31.
class CaptionRow {
  const CaptionRow(this.row, this.column, this.runs, {this.background = 0xFF000000});
  final int row, column;
  final List<CaptionRun> runs;
  final int background;

  String get text => runs.map((r) => r.text).join();
  int get end => column + text.length;
}

final _tag = RegExp(r'\{([^}]*)\}');
final _pos = RegExp(r'\\pos\((-?\d+),(-?\d+)\)');
final _color = RegExp(r'\\(3?)c&H([0-9A-Fa-f]{6})&');

/// What FFmpeg's caption decoder writes (mpv's sub-text/ass): each row has
/// its place on a 384x288 picture, and tags for colour, italics and
/// underlining that hold until changed.
List<CaptionRow> parseCaptions(String ass) {
  final out = <CaptionRow>[];
  for (final event in ass.split('\n')) {
    var color = 0xFFFFFFFF, back = 0xFF000000;
    var italic = false, underline = false;
    var row = 13;
    for (final line in event.split(r'\N')) {
      var column = 0, placed = false;
      final runs = <CaptionRun>[];
      int? rowBack;
      void add(String s) {
        s = s.replaceAll(r'\h', ' ').replaceAll('\u00A0', ' ');
        if (runs.isEmpty) {
          final t = s.trimLeft();
          column += s.length - t.length;
          s = t;
        }
        if (s.isEmpty) return;
        rowBack ??= back;
        runs.add(CaptionRun(s, color: color, italic: italic, underline: underline));
      }

      var at = 0;
      for (final m in _tag.allMatches(line)) {
        add(line.substring(at, m.start));
        at = m.end;
        final tag = m[1]!;
        final pos = _pos.firstMatch(tag);
        if (pos != null) {
          placed = true;
          column = ((int.parse(pos[1]!) + 0.5 - 38.4) / 9.6).round().clamp(0, 31);
          row = ((int.parse(pos[2]!) + 0.5 - 28.8) / 15.35).round().clamp(0, 14);
        }
        for (final c in _color.allMatches(tag)) {
          final bgr = int.parse(c[2]!, radix: 16);
          final argb = 0xFF000000 | (bgr & 0xFF) << 16 | (bgr & 0xFF00) | bgr >> 16;
          c[1]!.isEmpty ? color = argb : back = argb;
        }
        if (tag.contains(r'\i1')) italic = true;
        if (tag.contains(r'\i0')) italic = false;
        if (tag.contains(r'\u1')) underline = true;
        if (tag.contains(r'\u0')) underline = false;
      }
      add(line.substring(at));
      if (!placed && out.isNotEmpty && line != event) row = (row + 1).clamp(0, 14);
      while (runs.isNotEmpty) {
        final last = runs.removeLast();
        final t = last.text.trimRight();
        if (t.isEmpty) continue;
        runs.add(CaptionRun(t, color: last.color, italic: last.italic, underline: last.underline));
        break;
      }
      if (runs.isNotEmpty) out.add(CaptionRow(row, column, runs, background: rowBack!));
    }
  }
  return out;
}

/// Rows that belong together: those right under each other.
List<List<CaptionRow>> captionBlocks(List<CaptionRow> rows) {
  final sorted = [...rows]..sort((a, b) => a.row != b.row ? a.row - b.row : a.column - b.column);
  final out = <List<CaptionRow>>[];
  for (final r in sorted) {
    if (out.isNotEmpty && r.row - out.last.last.row == 1) {
      out.last.add(r);
    } else {
      out.add([r]);
    }
  }
  return out;
}
