import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../settings.dart';

/// A drawn button guide for a gamepad, a remote or a keyboard and mouse:
/// a sketch of the device with a line from each button to what it does in
/// the player. The labels follow the interface in use, since TV, Desktop
/// and Mobile give some buttons different jobs.
Future<void> showControlsGuide(BuildContext context, NavDevice device, UiMode ui) => showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('${device.label} controls', style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: 4),
              Text('While a disc is playing, in the ${ui.name == 'tv' ? 'TV' : ui.name == 'mobile' ? 'Mobile' : 'Desktop'} layout',
                  style: Theme.of(ctx).textTheme.bodySmall),
              const SizedBox(height: 8),
              Flexible(child: ControlsGuide(device: device, ui: ui)),
              for (final n in _notes(device))
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(n, style: Theme.of(ctx).textTheme.bodySmall),
                ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(autofocus: true, onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
              ),
            ]),
          ),
        ),
      ),
    );

List<String> _notes(NavDevice d) => switch (d) {
      NavDevice.gamepad => [
          'Pads with symbol buttons: ✕ is A, ○ is B, □ is X and △ is Y. A Steam Controller works in its gamepad layout.',
          if (Platform.isWindows)
            'On Windows, pads work in XInput mode: Xbox-style pads as they are; pads with a D/X switch set to X.',
          if (Platform.isLinux)
            'On Linux, most USB and Bluetooth pads work as they are: Xbox, PlayStation, Switch Pro and others.',
          if (Platform.isMacOS)
            'This build doesn\'t read gamepads yet; the layout applies to the Windows, Linux, Android and Google TV apps.',
        ],
      NavDevice.remote => [
          'Not every remote has every button. Arrows, OK and Back are enough for everything; the rest are shortcuts.',
        ],
      NavDevice.keyboardMouse => [
          '* Clicking the picture skips warnings and trailers when the Skip button is turned off in Playback.',
        ],
    };

/// The drawing on its own, scaled to fit.
class ControlsGuide extends StatelessWidget {
  const ControlsGuide({super.key, required this.device, required this.ui});
  final NavDevice device;
  final UiMode ui;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return AspectRatio(
      aspectRatio: _w / _h,
      child: CustomPaint(
        painter: _GuidePainter(
          device: device,
          ui: ui == UiMode.auto ? UiMode.desktop : ui,
          accent: t.colorScheme.primary,
          text: t.colorScheme.onSurface,
        ),
      ),
    );
  }
}

// Drawing space; scaled to the widget.
const double _w = 1100, _h = 560;

const _body = Color(0xFF2B2E36);
const _bodyEdge = Color(0xFF5A5F6B);
const _key = Color(0xFF3A3E48);

/// A line from one or more buttons to a label. The label sits beside
/// [to]: to its right, its left, above or below.
class _Callout {
  const _Callout(this.at, this.to, this.text, this.side);
  final List<Offset> at;
  final Offset to;
  final String text;
  final AxisDirection side;
}

class _GuidePainter extends CustomPainter {
  _GuidePainter({required this.device, required this.ui, required this.accent, required this.text});
  final NavDevice device;
  final UiMode ui;
  final Color accent;
  final Color text;

  bool get _tv => ui == UiMode.tv;
  bool get _desktop => ui == UiMode.desktop;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / _w;
    canvas.scale(s, s);
    final callouts = switch (device) {
      NavDevice.gamepad => _gamepad(canvas),
      NavDevice.remote => _remote(canvas),
      NavDevice.keyboardMouse => _keyboard(canvas),
    };
    final line = Paint()
      ..color = accent.withValues(alpha: 0.75)
      ..strokeWidth = 1.6;
    final shade = Paint()
      ..color = Colors.black.withValues(alpha: 0.55)
      ..strokeWidth = 4;
    for (final c in callouts) {
      for (final a in c.at) {
        canvas.drawLine(a, c.to, shade);
        canvas.drawLine(a, c.to, line);
        canvas.drawCircle(a, 4.5, Paint()..color = Colors.black54);
        canvas.drawCircle(a, 3.2, Paint()..color = accent);
      }
      canvas.drawCircle(c.to, 2.5, Paint()..color = accent);
      _label(canvas, c);
    }
  }

  // ---- shared drawing -------------------------------------------------------

  Paint get _fill => Paint()..color = _body;
  Paint get _edge => Paint()
    ..color = _bodyEdge
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2;

  void _shape(Canvas c, Path p) {
    c.drawPath(p.shift(const Offset(0, 6)), Paint()..color = Colors.black38);
    c.drawPath(p, _fill);
    c.drawPath(p, _edge);
  }

  void _button(Canvas c, Offset at, double r, {String? glyph, IconData? icon, Color? color}) {
    c.drawCircle(at, r, Paint()..color = color ?? _key);
    c.drawCircle(
        at,
        r,
        Paint()
          ..color = _bodyEdge
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4);
    if (glyph != null) _write(c, glyph, at, size: r * 1.05, weight: FontWeight.w700);
    if (icon != null) _icon(c, icon, at, r * 1.25);
  }

  void _pill(Canvas c, Rect r, {double radius = 8, Color? color}) {
    final rr = RRect.fromRectAndRadius(r, Radius.circular(radius));
    c.drawRRect(rr, Paint()..color = color ?? _key);
    c.drawRRect(
        rr,
        Paint()
          ..color = _bodyEdge
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4);
  }

  void _write(Canvas c, String s, Offset centre, {double size = 13, FontWeight weight = FontWeight.w600, Color? color}) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: TextStyle(color: color ?? Colors.white, fontSize: size, fontWeight: weight)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, centre - Offset(tp.width / 2, tp.height / 2));
  }

  void _icon(Canvas c, IconData i, Offset centre, double size, {Color color = Colors.white}) {
    final tp = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(i.codePoint),
        style: TextStyle(fontFamily: i.fontFamily, package: i.fontPackage, fontSize: size, color: color),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, centre - Offset(tp.width / 2, tp.height / 2));
  }

  void _label(Canvas c, _Callout co) {
    const pad = 8.0;
    final vertical = co.side == AxisDirection.up || co.side == AxisDirection.down;
    final tp = TextPainter(
      text: TextSpan(style: TextStyle(color: text, fontSize: 17, height: 1.25), children: _spans(co.text)),
      textDirection: TextDirection.ltr,
      textAlign: vertical
          ? TextAlign.center
          : co.side == AxisDirection.left
              ? TextAlign.right
              : TextAlign.left,
    )..layout(maxWidth: vertical ? 220 : 300);
    final o = switch (co.side) {
      AxisDirection.right => Offset(co.to.dx + pad, co.to.dy - tp.height / 2),
      AxisDirection.left => Offset(co.to.dx - pad - tp.width, co.to.dy - tp.height / 2),
      AxisDirection.up => Offset(co.to.dx - tp.width / 2, co.to.dy - pad - tp.height),
      AxisDirection.down => Offset(co.to.dx - tp.width / 2, co.to.dy + pad),
    };
    tp.paint(c, o);
  }

  /// The first line of a label in bold: the button's main job.
  List<TextSpan> _spans(String s) {
    final i = s.indexOf('\n');
    if (i < 0) return [TextSpan(text: s, style: const TextStyle(fontWeight: FontWeight.w700))];
    return [
      TextSpan(text: s.substring(0, i), style: const TextStyle(fontWeight: FontWeight.w700)),
      TextSpan(text: s.substring(i), style: TextStyle(color: text.withValues(alpha: 0.75), fontSize: 15)),
    ];
  }

  // ---- gamepad --------------------------------------------------------------

  /// A twin-grip pad: d-pad and face buttons up top in round wells, both
  /// sticks low and side by side, Back / Start between them.
  List<_Callout> _gamepad(Canvas c) {
    // Triggers sit behind the body.
    for (final r in const [Rect.fromLTRB(404, 148, 480, 196), Rect.fromLTRB(620, 148, 696, 196)]) {
      _pill(c, r, radius: 16, color: const Color(0xFF24272E));
    }
    _write(c, 'LT', const Offset(442, 162), size: 11, color: Colors.white60);
    _write(c, 'RT', const Offset(658, 162), size: 11, color: Colors.white60);

    final body = Path()
      ..moveTo(550, 206)
      ..cubicTo(500, 204, 452, 186, 420, 188)
      ..cubicTo(396, 190, 378, 212, 376, 246)
      ..cubicTo(372, 322, 368, 396, 390, 432)
      ..cubicTo(404, 456, 440, 464, 458, 444)
      ..cubicTo(474, 426, 478, 392, 490, 372)
      ..cubicTo(504, 352, 528, 350, 550, 350)
      ..cubicTo(572, 350, 596, 352, 610, 372)
      ..cubicTo(622, 392, 626, 426, 642, 444)
      ..cubicTo(660, 464, 696, 456, 710, 432)
      ..cubicTo(732, 396, 728, 322, 724, 246)
      ..cubicTo(722, 212, 704, 190, 680, 188)
      ..cubicTo(648, 186, 600, 204, 550, 206)
      ..close();
    c.drawPath(body.shift(const Offset(0, 7)), Paint()..color = Colors.black45);
    c.drawPath(
        body,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF3A3E47), Color(0xFF22252B)],
          ).createShader(const Rect.fromLTRB(370, 186, 730, 466)));
    c.drawPath(body, _edge);

    // Bumpers along the top edge.
    _pill(c, const Rect.fromLTRB(394, 180, 488, 200), radius: 10, color: const Color(0xFF30333B));
    _pill(c, const Rect.fromLTRB(612, 180, 706, 200), radius: 10, color: const Color(0xFF30333B));
    _write(c, 'LB', const Offset(441, 190), size: 10, color: Colors.white70);
    _write(c, 'RB', const Offset(659, 190), size: 10, color: Colors.white70);

    void well(Offset at, double r) {
      c.drawCircle(at, r, Paint()..color = const Color(0xFF1A1C21));
      c.drawCircle(
          at,
          r,
          Paint()
            ..color = const Color(0xFF4A4F5A)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2);
    }

    void stick(Offset at) {
      well(at, 36);
      c.drawCircle(at + const Offset(0, 3), 27, Paint()..color = Colors.black54);
      c.drawCircle(
          at,
          27,
          Paint()
            ..shader = const RadialGradient(colors: [Color(0xFF4A4E58), Color(0xFF2A2D34)])
                .createShader(Rect.fromCircle(center: at, radius: 27)));
      c.drawCircle(
          at,
          19,
          Paint()
            ..color = const Color(0xFF5A5F6B)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2);
    }

    // D-pad in its well.
    const dpad = Offset(440, 252);
    well(dpad, 42);
    final cross = Path.combine(
      PathOperation.union,
      Path()..addRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: dpad, width: 24, height: 68), const Radius.circular(5))),
      Path()..addRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: dpad, width: 68, height: 24), const Radius.circular(5))),
    );
    c.drawPath(cross, Paint()..color = const Color(0xFF3B3F48));
    c.drawPath(
        cross,
        Paint()
          ..color = _bodyEdge
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2);
    c.drawCircle(dpad, 6, Paint()..color = const Color(0xFF30333A));

    // Face buttons in theirs.
    const face = Offset(660, 252);
    well(face, 46);
    _button(c, face + const Offset(0, -27), 14, glyph: 'Y', color: const Color(0xFFC9A132));
    _button(c, face + const Offset(-27, 0), 14, glyph: 'X', color: const Color(0xFF3C72C4));
    _button(c, face + const Offset(27, 0), 14, glyph: 'B', color: const Color(0xFFC2443B));
    _button(c, face + const Offset(0, 27), 14, glyph: 'A', color: const Color(0xFF3F9B47));

    stick(const Offset(496, 318));
    stick(const Offset(604, 318));

    // Middle: Back, the centre button, Start, Mode.
    _pill(c, const Rect.fromLTWH(502, 226, 28, 12), radius: 6);
    _pill(c, const Rect.fromLTWH(570, 226, 28, 12), radius: 6);
    _write(c, 'BACK', const Offset(516, 248), size: 8, color: Colors.white54);
    _write(c, 'START', const Offset(584, 248), size: 8, color: Colors.white54);
    _button(c, const Offset(550, 238), 15, color: const Color(0xFF2E3138));
    c.drawCircle(const Offset(550, 238), 7, Paint()..color = const Color(0xFF454A55));
    _pill(c, const Rect.fromLTWH(540, 268, 20, 9), radius: 4);
    c.drawCircle(const Offset(568, 272), 2.5, Paint()..color = const Color(0xFF4CAF50));

    final dpadText = _tv
        ? 'D-pad or left stick\nMove in disc menus · ← → 10 s · ↑ timeline'
        : _desktop
            ? 'D-pad or left stick\nMove in disc menus · ← → 10 s · ↑ ↓ volume'
            : 'D-pad or left stick\nMove in disc menus · ← → 10 s · ↑ ↓ controls';
    return [
      _Callout(const [Offset(408, 160)], const Offset(330, 70), 'Back 10 seconds', AxisDirection.left),
      _Callout(const [Offset(396, 190)], const Offset(330, 135), 'Previous chapter', AxisDirection.left),
      _Callout(const [Offset(406, 252), Offset(470, 336)], const Offset(330, 270), dpadText, AxisDirection.left),
      _Callout(const [Offset(512, 226)], const Offset(480, 110), 'Pop-up menu (Blu-ray)\nRoot menu (DVD)', AxisDirection.up),
      _Callout(const [Offset(588, 226)], const Offset(625, 110), _tv ? 'BeamDisc menu' : 'Show the controls',
          AxisDirection.up),
      _Callout(const [Offset(692, 160)], const Offset(770, 70), 'Forward 10 seconds\nAlso skips warnings and trailers',
          AxisDirection.right),
      _Callout(const [Offset(704, 190)], const Offset(770, 140), 'Next chapter\nAlso skips warnings and trailers',
          AxisDirection.right),
      _Callout([face + const Offset(10, -37)], const Offset(770, 210),
          _tv ? 'Show or hide the timeline' : 'Show or hide the controls', AxisDirection.right),
      _Callout([face + const Offset(41, 0)], const Offset(770, 270),
          _tv ? 'Back\nCloses the disc\'s pop-up · BeamDisc menu' : 'Back\nCloses the disc\'s pop-up · controls',
          AxisDirection.right),
      _Callout([face + const Offset(10, 37)], const Offset(770, 340),
          _tv ? 'OK\nSelects in menus · BeamDisc menu during the film' : 'OK\nSelects in menus · play / pause',
          AxisDirection.right),
      _Callout([face + const Offset(-27, 14)], const Offset(720, 480), 'Play / pause', AxisDirection.down),
    ];
  }

  // ---- remote ---------------------------------------------------------------

  List<_Callout> _remote(Canvas c) {
    _shape(c, Path()..addRRect(RRect.fromRectAndRadius(const Rect.fromLTRB(486, 36, 614, 524), const Radius.circular(56))));
    _button(c, const Offset(550, 72), 9, icon: Icons.power_settings_new);

    // Arrow ring and OK.
    const ring = Offset(550, 150);
    _button(c, ring, 50);
    for (final a in const [Offset(0, -37), Offset(0, 37), Offset(-37, 0), Offset(37, 0)]) {
      c.drawCircle(ring + a, 3, Paint()..color = Colors.white70);
    }
    _button(c, ring, 23, color: const Color(0xFF4A4F5B));
    _write(c, 'OK', ring, size: 13);

    _button(c, const Offset(514, 228), 15, icon: Icons.arrow_back);
    _button(c, const Offset(550, 228), 15, icon: Icons.home_outlined);
    _button(c, const Offset(586, 228), 15, icon: Icons.menu);

    _button(c, const Offset(514, 278), 15, icon: Icons.fast_rewind);
    _button(c, const Offset(550, 278), 15, icon: Icons.play_arrow);
    _button(c, const Offset(586, 278), 15, icon: Icons.fast_forward);
    _button(c, const Offset(514, 324), 15, icon: Icons.skip_previous);
    _button(c, const Offset(586, 324), 15, icon: Icons.skip_next);

    _pill(c, const Rect.fromLTWH(572, 356, 28, 84), radius: 14);
    _write(c, '+', const Offset(586, 372), size: 18);
    _write(c, '−', const Offset(586, 424), size: 18);

    const colours = [Color(0xFFD9443A), Color(0xFF3FAE4E), Color(0xFFE3C039), Color(0xFF3A7BD9)];
    for (var i = 0; i < 4; i++) {
      _pill(c, Rect.fromCenter(center: Offset(517 + i * 22.0, 476), width: 17, height: 11), radius: 3, color: colours[i]);
    }

    final arrows = _tv
        ? 'Arrows\nMove in disc menus\nDuring the film: ← → 10 s, ↑ timeline'
        : _desktop
            ? 'Arrows\nMove in disc menus\nDuring the film: ← → 10 s, ↑ ↓ volume'
            : 'Arrows\nMove in disc menus\nDuring the film: ← → 10 s, ↑ ↓ controls';
    return [
      _Callout(const [Offset(500, 150)], const Offset(420, 130), arrows, AxisDirection.left),
      _Callout(const [Offset(499, 228)], const Offset(420, 228),
          _tv ? 'Back\nCloses the disc\'s pop-up · BeamDisc menu' : 'Back\nCloses the disc\'s pop-up · controls',
          AxisDirection.left),
      _Callout(const [Offset(499, 278)], const Offset(420, 290), 'Back 10 seconds', AxisDirection.left),
      _Callout(const [Offset(499, 324)], const Offset(420, 350), 'Previous chapter', AxisDirection.left),
      _Callout(const [Offset(517, 482), Offset(539, 482), Offset(561, 482), Offset(583, 482)], const Offset(420, 470),
          'Colour buttons\nFor Blu-ray menus that ask for them', AxisDirection.left),
      _Callout(const [Offset(573, 150)], const Offset(680, 150),
          _tv ? 'OK\nSelects in menus · BeamDisc menu during the film' : 'OK\nSelects in menus · play / pause',
          AxisDirection.right),
      _Callout(const [Offset(601, 228)], const Offset(680, 205), _tv ? 'Menu\nBeamDisc menu' : "Menu\nThe disc's root menu",
          AxisDirection.right),
      _Callout(const [Offset(550, 243)], const Offset(680, 252), 'Home\nLeaves BeamDisc', AxisDirection.right),
      _Callout(const [Offset(601, 278)], const Offset(680, 295), 'Forward 10 seconds\nAlso skips warnings', AxisDirection.right),
      _Callout(const [Offset(550, 293)], const Offset(680, 345), 'Play / pause', AxisDirection.right),
      _Callout(const [Offset(601, 324)], const Offset(680, 390), 'Next chapter\nAlso skips warnings', AxisDirection.right),
      _Callout(const [Offset(600, 410)], const Offset(680, 440),
          Platform.isAndroid ? "Volume\nAndroid's own, for the speaker in use" : 'Volume', AxisDirection.right),
    ];
  }

  // ---- keyboard and mouse ---------------------------------------------------

  static const double _u = 34, _kx = 180, _gap = 3;
  static const _rowY = [195.0, 239.0, 275.0, 311.0, 347.0, 383.0];

  // Each row: (label, width in key units); '' with a width is a gap.
  static const _rows = <List<(String, double)>>[
    [('Esc', 1), ('', .5), ('F1', 1), ('F2', 1), ('F3', 1), ('F4', 1), ('', .5), ('F5', 1), ('F6', 1), ('F7', 1), ('F8', 1),
      ('', .5), ('F9', 1), ('F10', 1), ('F11', 1), ('F12', 1)],
    [('`', 1), ('1', 1), ('2', 1), ('3', 1), ('4', 1), ('5', 1), ('6', 1), ('7', 1), ('8', 1), ('9', 1), ('0', 1),
      ('-', 1), ('=', 1), ('Backspace', 2)],
    [('Tab', 1.5), ('Q', 1), ('W', 1), ('E', 1), ('R', 1), ('T', 1), ('Y', 1), ('U', 1), ('I', 1), ('O', 1), ('P', 1),
      ('[', 1), (']', 1), ('\\', 1.5)],
    [('Caps', 1.75), ('A', 1), ('S', 1), ('D', 1), ('F', 1), ('G', 1), ('H', 1), ('J', 1), ('K', 1), ('L', 1), (';', 1),
      ("'", 1), ('Enter', 2.25)],
    [('Shift', 2.25), ('Z', 1), ('X', 1), ('C', 1), ('V', 1), ('B', 1), ('N', 1), ('M', 1), (',', 1), ('.', 1), ('/', 1),
      ('Shift ', 2.75)],
    [('Ctrl', 1.5), ('Win', 1.25), ('Alt', 1.25), ('Space', 6.25), ('Alt ', 1.25), ('Fn', 1.25), ('Ctrl ', 2.25)],
  ];

  // The block of page and arrow keys to the right: (label, column, row).
  static const _nav = [
    ('Ins', 0, 1), ('Home', 1, 1), ('PgUp', 2, 1),
    ('Del', 0, 2), ('End', 1, 2), ('PgDn', 2, 2),
    ('↑', 1, 4), ('←', 0, 5), ('↓', 1, 5), ('→', 2, 5),
  ];

  List<_Callout> _keyboard(Canvas c) {
    _shape(c, Path()..addRRect(RRect.fromRectAndRadius(const Rect.fromLTRB(164, 180, 832, 432), const Radius.circular(14))));

    final used = <String>{
      'Esc', 'F', 'F11', 'T', 'P', 'M', 'R', 'G', 'Y', 'B', 'Backspace', 'Enter', 'Space', 'PgUp', 'PgDn', '↑', '↓', '←', '→',
      if (_tv) 'Tab',
    };
    if (!_desktop) used.removeAll({'F', 'F11'});
    final at = <String, Rect>{};
    for (var r = 0; r < _rows.length; r++) {
      var x = _kx;
      for (final (label, w) in _rows[r]) {
        if (label.isNotEmpty) {
          final rect = Rect.fromLTWH(x + _gap / 2, _rowY[r], w * _u - _gap, 32);
          at[label] = rect;
          _keycap(c, rect, label, used.contains(label));
        }
        x += w * _u;
      }
    }
    const navX = _kx + 15.5 * _u;
    for (final (label, col, row) in _nav) {
      final rect = Rect.fromLTWH(navX + col * _u + _gap / 2, _rowY[row], _u - _gap, 32);
      at[label] = rect;
      _keycap(c, rect, label, used.contains(label));
    }

    // Mouse.
    final mouse = RRect.fromRectAndRadius(const Rect.fromLTRB(900, 214, 990, 362), const Radius.circular(45));
    _shape(c, Path()..addRRect(mouse));
    c.drawLine(const Offset(945, 214), const Offset(945, 268), _edge);
    c.drawLine(const Offset(900, 268), const Offset(990, 268), _edge);
    _pill(c, const Rect.fromLTWH(939, 232, 12, 26), radius: 6);

    Offset top(String k) => at[k]!.topCenter + const Offset(0, 4);
    Offset bottom(String k) => at[k]!.bottomCenter - const Offset(0, 4);

    final arrows = _tv
        ? 'Arrows\nMove in disc menus\n← → 10 s · ↑ timeline'
        : _desktop
            ? 'Arrows\nMove in disc menus\n← → 10 s · ↑ ↓ volume'
            : 'Arrows\nMove in disc menus\n← → 10 s · ↑ ↓ controls';
    final mouseText = _desktop
        ? 'Mouse\nClick disc menu buttons\nDouble-click: fullscreen\nWheel: volume\nClick: skip warnings*'
        : 'Mouse\nClick disc menu buttons\nClick: skip warnings*';
    return [
      _Callout([top('Esc')], const Offset(200, 120),
          _tv
              ? 'Esc\nClose pop-up\nBeamDisc menu'
              : _desktop
                  ? 'Esc\nClose pop-up\nLeave fullscreen'
                  : 'Esc\nClose pop-up\nControls',
          AxisDirection.up),
      if (_tv) _Callout([top('Tab')], const Offset(60, 290), 'Tab\nBeamDisc menu', AxisDirection.up),
      _Callout([top('T')], const Offset(384, 160), 'T\nTop menu', AxisDirection.up),
      _Callout([top('P')], const Offset(600, 160), 'P\nPop-up menu (Blu-ray)', AxisDirection.up),
      if (_desktop) _Callout([top('F')], const Offset(520, 80), 'F or F11\nFullscreen', AxisDirection.up),
      _Callout([top('Backspace')], const Offset(690, 80), 'Backspace\nPrevious disc menu', AxisDirection.up),
      _Callout([top('PgUp'), top('PgDn')], const Offset(890, 120),
          'PgUp / PgDn\nPrevious / next chapter\nPgDn also skips warnings', AxisDirection.up),
      _Callout([bottom('G')], const Offset(140, 470), 'R G Y B\nColour buttons (Blu-ray)', AxisDirection.down),
      _Callout([bottom('Space')], const Offset(330, 470), 'Space\nPlay / pause', AxisDirection.down),
      _Callout([bottom('M')], const Offset(500, 470), 'M\nRoot menu', AxisDirection.down),
      _Callout([bottom('Enter')], const Offset(640, 470),
          _tv ? 'Enter\nSelect · BeamDisc menu' : 'Enter\nSelect · play / pause', AxisDirection.down),
      _Callout([bottom('↓'), bottom('←'), bottom('→')], const Offset(800, 470), arrows, AxisDirection.down),
      _Callout(const [Offset(945, 340)], const Offset(1000, 400), mouseText, AxisDirection.down),
    ];
  }

  void _keycap(Canvas c, Rect r, String label, bool used) {
    final rr = RRect.fromRectAndRadius(r, const Radius.circular(5));
    c.drawRRect(rr, Paint()..color = used ? accent.withValues(alpha: 0.35) : _key);
    c.drawRRect(
        rr,
        Paint()
          ..color = used ? accent : _bodyEdge
          ..style = PaintingStyle.stroke
          ..strokeWidth = used ? 1.8 : 1);
    _write(c, label.trim(), r.center, size: label.length > 3 ? 10 : 12, color: used ? Colors.white : Colors.white54);
  }

  @override
  bool shouldRepaint(_GuidePainter o) => o.device != device || o.ui != ui || o.accent != accent || o.text != text;
}
