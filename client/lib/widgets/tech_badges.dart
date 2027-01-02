/// The plates on a title's page that say what the disc holds, like those on
/// the front of an amplifier: "DVD-9 / DUAL LAYER", "5.1 / DOLBY DIGITAL".
///
/// They are this app's own design and use plain words, not the formats'
/// logos, which are trademarks.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../disc_structure.dart';

enum BadgeIcon { none, disc, speakers }

class TechBadge {
  const TechBadge(this.big, this.small, {this.icon = BadgeIcon.none, this.layers = 1});
  final String big;
  final String small;
  final BadgeIcon icon;

  /// Rings drawn on a disc.
  final int layers;
}

/// The badges for a disc whose film is [film] (null: no film, only what the
/// disc itself is). Nothing is guessed: what isn't known has no badge.
List<TechBadge> badgesFor(DiscStructure s, DiscTitle? film) {
  final layers = switch (s.disc) { 'DVD-9' || 'BD-50' || 'HD DVD-30' || 'UHD-50' || 'UHD-66' => 2, 'UHD-100' => 3, _ => 1 };
  final out = <TechBadge>[
    if (s.disc.isNotEmpty)
      TechBadge(s.disc.replaceFirst('HD DVD', 'HD'), s.disc.startsWith('HD DVD') ? 'HD DVD' : s.disc == 'SVCD' ? 'SUPER VIDEO CD' : s.disc.startsWith('VCD') ? 'VIDEO CD' : const ['', 'SINGLE LAYER', 'DUAL LAYER', 'TRIPLE LAYER'][layers],
          icon: BadgeIcon.disc, layers: layers),
  ];
  if (film == null) return out;
  if (s.lines == '2160p') {
    out.add(const TechBadge('4K', '2160p'));
  } else if (s.lines.isNotEmpty) {
    final hd = switch (s.lines) { '1080p' || '1080i' => 'FULL HD', '720p' => 'HD', _ => '' };
    final standard = film.standard == 'NTSC' || film.standard == 'PAL' ? film.standard : 'VIDEO';
    out.add(TechBadge(s.lines, hd.isEmpty ? standard : hd));
  }
  if (film.aspect == '16:9') out.add(const TechBadge('16:9', 'WIDESCREEN'));
  if (film.aspect == '4:3') out.add(const TechBadge('4:3', 'FULL SCREEN'));
  if (s.hdr.isNotEmpty) out.add(TechBadge(s.hdr == 'Dolby Vision' ? 'VISION' : s.hdr, s.hdr == 'Dolby Vision' ? 'DOLBY HDR' : 'HIGH DYNAMIC RANGE'));
  // Each kind of sound once, however many languages it comes in.
  final seen = <String>{};
  for (final a in film.audio) {
    if (a.note.isNotEmpty || a.layout.isEmpty) continue;
    final name = switch (a.name) {
      'Dolby TrueHD with Dolby Atmos' => 'DOLBY TRUEHD + ATMOS',
      'DTS-HD Master Audio with DTS:X' => 'DTS-HD MA + DTS:X',
      '' => switch (a.codec) { 'ac3' => 'DOLBY DIGITAL', 'eac3' => 'DOLBY DIGITAL PLUS', 'dts' => 'DTS', 'lpcm' => 'PCM', 'mpeg' => 'MPEG AUDIO', 'truehd' => 'DOLBY TRUEHD', _ => '' },
      final n => n.toUpperCase(),
    };
    if (name.isEmpty) continue;
    final small = a.surround && name == 'DOLBY DIGITAL' ? 'DOLBY SURROUND' : name;
    if (seen.length < 4 && seen.add('${a.layout} $small')) {
      out.add(TechBadge(a.layout, small, icon: BadgeIcon.speakers));
    }
  }
  if (film.captions) out.add(const TechBadge('CC', 'CAPTIONS'));
  if (film.pip) out.add(const TechBadge('PiP', 'PICTURE-IN-PICTURE'));
  return out;
}

class TechBadges extends StatelessWidget {
  const TechBadges(this.badges, {super.key});
  final List<TechBadge> badges;

  @override
  Widget build(BuildContext context) =>
      Wrap(spacing: 8, runSpacing: 8, children: [for (final b in badges) _Plate(b)]);
}

class _Plate extends StatelessWidget {
  const _Plate(this.b);
  final TechBadge b;

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFFE7E9EE);
    final plate = Container(
      constraints: const BoxConstraints(minHeight: 46),
      padding: const EdgeInsets.fromLTRB(11, 5, 11, 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: const Color(0xFF8F95A3), width: 1.5),
        gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF262830), Color(0xFF1B1C22)]),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (b.icon != BadgeIcon.none) ...[
          CustomPaint(
              size: const Size.square(22),
              painter: b.icon == BadgeIcon.disc ? _DiscPainter(b.layers, ink) : _SpeakerPainter(b.big, ink)),
          const SizedBox(width: 9),
        ],
        Flexible(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(b.big, style: const TextStyle(color: Colors.white, fontSize: 19, height: 1.1, fontWeight: FontWeight.w800, letterSpacing: 0.3)),
            Text(b.small,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFB9BDC8), fontSize: 10, height: 1.2, fontWeight: FontWeight.w600, letterSpacing: 1.1)),
          ]),
        ),
      ]),
    );
    return Semantics(label: '${b.big} ${b.small}', excludeSemantics: true, child: plate);
  }
}

/// A disc with a ring for each layer.
class _DiscPainter extends CustomPainter {
  _DiscPainter(this.layers, this.color);
  final int layers;
  final Color color;

  @override
  void paint(Canvas c, Size s) {
    final k = s.width / 24, o = s.center(Offset.zero);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3 * k;
    for (var i = 0; i < layers; i++) {
      c.drawCircle(o, (9.5 - i * 2.4) * k, line);
    }
    c.drawCircle(o, 1.8 * k, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_DiscPainter old) => old.layers != layers || old.color != color;
}

/// Where the speakers stand around the listener. The subwoofer isn't drawn:
/// it has no set place, and the ".1" beside the picture says it's there.
class _SpeakerPainter extends CustomPainter {
  _SpeakerPainter(this.layout, this.color);
  final String layout;
  final Color color;

  @override
  void paint(Canvas c, Size s) {
    final k = s.width / 24, o = Offset(12 * k, 13 * k);
    final fill = Paint()..color = color;
    c.drawCircle(o, 2.6 * k, Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 * k);
    final at = switch (int.tryParse(layout.split('.').first) ?? 0) {
      1 => const [0],
      2 => const [-35, 35],
      3 => const [-35, 0, 35],
      4 => const [-35, 35, -115, 115],
      5 => const [-35, 0, 35, -115, 115],
      6 => const [-35, 0, 35, -115, 115, 180],
      7 => const [-35, 0, 35, -90, 90, -145, 145],
      _ => const <int>[],
    };
    for (final a in at) {
      final r = a * math.pi / 180;
      c.drawCircle(o + Offset(math.sin(r), -math.cos(r)) * (9 * k), 2 * k, fill);
    }
  }

  @override
  bool shouldRepaint(_SpeakerPainter old) => old.layout != layout || old.color != color;
}
