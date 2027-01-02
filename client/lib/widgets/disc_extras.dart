import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';

import '../api.dart';
import '../ps3_theme.dart';
import '../settings.dart';
import 'disc_files.dart';
import 'disc_viewer.dart';

/// What a disc brings for the player's own menu: the picture a DVD or Blu-ray
/// player or a PlayStation 3 shows for it, and PlayStation 3 themes, each as
/// that console's menu would look with it; and the way to what's in a DVD's
/// DVD-ROM part. Nothing at all for other discs.
class DiscExtrasPanel extends StatefulWidget {
  const DiscExtrasPanel({super.key, required this.api, required this.disc, required this.title, required this.width, required this.mode, required this.child});
  final BeamDiscApi api;
  final Disc disc;
  final UiMode mode;

  /// The film's, for the mockup.
  final String title;

  /// How wide they are at the right of [child], or null for under it.
  final double? width;
  final Widget child;

  @override
  State<DiscExtrasPanel> createState() => _DiscExtrasPanelState();
}

class _DiscExtrasPanelState extends State<DiscExtrasPanel> {
  List<DiscExtra> _extras = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(DiscExtrasPanel old) {
    super.didUpdateWidget(old);
    if (old.disc.id != widget.disc.id) {
      _extras = const [];
      _load();
    }
  }

  Future<void> _load() async {
    final d = widget.disc;
    if (!d.kind.isBluray && d.kind != DiscKind.dvdVideo) return;
    try {
      final x = await widget.api.extras(d);
      if (mounted && widget.disc.id == d.id) setState(() => _extras = x);
    } on Object {
      // The page is complete without them.
    }
  }

  @override
  Widget build(BuildContext context) {
    List<DiscExtra> of(ExtraKind k) => _extras.where((e) => e.kind == k).toList();
    final picture = of(ExtraKind.picture).firstOrNull;
    final jacket = of(ExtraKind.jacket).firstOrNull;
    final themes = of(ExtraKind.theme).take(4).toList();
    final files = _extras.where((e) => e.kind.isFile).toList();
    final image = picture == null ? null : NetworkImage(picture.url, headers: widget.api.authHeaders);
    // The page keeps its place in the tree whether or not there are any.
    final beside = widget.width != null && (picture != null || jacket != null || themes.isNotEmpty || files.isNotEmpty);
    final list = [
      if (jacket != null) _Jacket(api: widget.api, jacket: jacket, key: ValueKey(jacket.url)),
      if (image != null)
        _Framed(
          label: 'Disc Icon',
          open: (_) => ViewerPicture(image),
          child: Image(
            image: image,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
            semanticLabel: 'Disc icon',
            errorBuilder: (_, __, ___) => const Padding(
              padding: EdgeInsets.all(20),
              child: Text("This picture can't be shown", style: TextStyle(color: Colors.white38)),
            ),
          ),
        ),
      for (final t in themes) _ThemeTile(api: widget.api, theme: t, title: widget.title, picture: image, key: ValueKey(t.url)),
      if (files.isNotEmpty)
        OutlinedButton.icon(
          icon: const Icon(Icons.folder_open_outlined),
          label: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('DVD-ROM'),
              // (In the button's own color, which changes when it's lit.)
              Opacity(opacity: 0.75, child: Text(filesSummary(files), textAlign: TextAlign.center, style: const TextStyle(fontSize: 12))),
            ]),
          ),
          onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                  builder: (_) => DiscFilesPage(api: widget.api, title: widget.title, files: files, ui: widget.mode))),
        ),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: widget.child),
        if (beside) ...[
          const SizedBox(width: 36),
          Padding(
            padding: const EdgeInsets.only(top: 40),
            child: SizedBox(width: widget.width, child: Column(children: list)),
          ),
        ],
      ]),
      if (!beside && list.isNotEmpty) ...[
        const SizedBox(height: 20),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Column(children: list),
        ),
      ],
    ]);
  }
}

class _Jacket extends StatefulWidget {
  const _Jacket({super.key, required this.api, required this.jacket});
  final BeamDiscApi api;
  final DiscExtra jacket;

  @override
  State<_Jacket> createState() => _JacketState();
}

class _JacketState extends State<_Jacket> {
  late final _picture = jacketPicture(widget.api, widget.jacket);

  @override
  Widget build(BuildContext context) => FutureBuilder(
        future: _picture,
        builder: (context, s) {
          final b = s.data;
          if (b == null) return const SizedBox.shrink();
          // Always made for a 4:3 screen; its dots aren't square.
          Widget image() => AspectRatio(
              aspectRatio: 4 / 3,
              child: Image.memory(b, fit: BoxFit.fill, filterQuality: FilterQuality.medium, semanticLabel: 'Disc icon'));
          return _Framed(
              label: 'Disc Icon', open: (_) => ViewerFrame(size: const Size(1280, 960), child: image()), child: image());
        },
      );
}

/// A picture with its name under it; opens large.
class _Framed extends StatelessWidget {
  const _Framed({required this.label, required this.child, required this.open});
  final String label;
  final Widget child;
  final WidgetBuilder open;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(children: [
          Material(
            color: Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(10),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => showViewer(context, count: 1, name: (_) => label, show: (c, _) => open(c)),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260, minHeight: 60),
                child: Center(widthFactor: 1, heightFactor: 1, child: child),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(label, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
        ]),
      );
}

class _ThemeTile extends StatefulWidget {
  const _ThemeTile({super.key, required this.api, required this.theme, required this.title, required this.picture});
  final BeamDiscApi api;
  final DiscExtra theme;
  final String title;
  final ImageProvider? picture;

  @override
  State<_ThemeTile> createState() => _ThemeTileState();
}

class _ThemeTileState extends State<_ThemeTile> {
  Ps3Theme? _theme;
  final _icons = <String, ui.Image>{};
  ui.Image? _back;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<ui.Image?> _image(Ps3Picture? p, {int? width}) async {
    if (p == null) return null;
    try {
      if (p.file case final f?) {
        final codec = await ui.instantiateImageCodec(f, targetWidth: width);
        final frame = await codec.getNextFrame();
        codec.dispose();
        return frame.image;
      }
      final done = Completer<ui.Image>();
      ui.decodeImageFromPixels(p.rgba!, p.width, p.height, ui.PixelFormat.rgba8888, done.complete);
      return await done.future;
    } on Exception {
      return null;
    }
  }

  Future<void> _load() async {
    try {
      final t = await compute(Ps3Theme.read, await widget.api.extra(widget.theme));
      if (t == null) throw const FormatException();
      final back = await _image(t.background, width: 1280);
      final icons = <String, ui.Image>{};
      for (final e in t.icons.entries) {
        final i = await _image(e.value);
        if (i != null) icons[e.key] = i;
      }
      if (!mounted) {
        back?.dispose();
        for (final i in icons.values) {
          i.dispose();
        }
        return;
      }
      setState(() {
        _theme = t;
        _back = back;
        _icons.addAll(icons);
      });
    } on Object {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _back?.dispose();
    for (final i in _icons.values) {
      i.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return const SizedBox.shrink();
    final t = _theme;
    if (t == null) return const AspectRatio(aspectRatio: 16 / 9, child: Center(child: CircularProgressIndicator()));
    final mockup = XmbMockup(back: _back, icons: _icons, title: widget.title, picture: widget.picture);
    return _Framed(
      label: 'PlayStation 3 theme${t.name.isEmpty ? '' : ': ${t.name}'}',
      open: (_) => ViewerFrame(size: const Size(1920, 1080), child: mockup),
      child: mockup,
    );
  }
}

/// The PlayStation 3's menu, drawn here: a row of categories, and what the
/// chosen one holds in a column through it.
class XmbMockup extends StatelessWidget {
  const XmbMockup({super.key, required this.back, required this.icons, required this.title, this.picture});
  final ui.Image? back;
  final Map<String, ui.Image> icons;
  final String title;
  final ImageProvider? picture;

  static const _row = [
    (['icon_user', 'icon_newuser'], Icons.person_outline),
    (['icon_setting'], Icons.settings_outlined),
    (['icon_photo'], Icons.photo_camera_outlined),
    (['icon_music'], Icons.music_note_outlined),
    (['icon_video'], Icons.movie_outlined),
    (['icon_tv'], Icons.tv),
    (['icon_game'], Icons.sports_esports_outlined),
    (['icon_network'], Icons.public),
    (['icon_friend'], Icons.people_outline),
  ];
  static const _chosen = 4;

  Widget _icon(List<String> names, IconData plain, double size) {
    final own = names.map((n) => icons[n]).nonNulls.firstOrNull;
    return SizedBox(
      width: size,
      height: size,
      child: own != null
          ? RawImage(image: own, fit: BoxFit.contain, filterQuality: FilterQuality.medium)
          : Icon(plain, size: size * 0.8, color: Colors.white, shadows: const [Shadow(blurRadius: 6, color: Colors.black54)]),
    );
  }

  @override
  Widget build(BuildContext context) => AspectRatio(
        aspectRatio: 16 / 9,
        // Drawn on a screen of one size, and that made to fit.
        child: FittedBox(
          child: SizedBox(
            width: 1280,
            height: 720,
            child: DefaultTextStyle(
              style: const TextStyle(color: Colors.white, fontSize: 26, shadows: [Shadow(blurRadius: 5, color: Colors.black87)]),
              child: Stack(fit: StackFit.expand, children: [
                if (back != null)
                  RawImage(image: back, fit: BoxFit.cover, filterQuality: FilterQuality.medium)
                else
                  const DecoratedBox(
                    decoration: BoxDecoration(
                        gradient: LinearGradient(
                            begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF16324F), Color(0xFF3C6E9E), Color(0xFF0E1E33)])),
                  ),
                for (final (i, (names, plain)) in _row.indexed)
                  Positioned(
                    left: 380 + (i - _chosen) * 128.0 - (i == _chosen ? 12 : 0),
                    top: i == _chosen ? 138 : 150,
                    child: Opacity(opacity: i == _chosen ? 1 : 0.7, child: _icon(names, plain, i == _chosen ? 104 : 80)),
                  ),
                const Positioned(left: 330, top: 246, width: 188, child: Text('Video', textAlign: TextAlign.center, style: TextStyle(fontSize: 22))),
                Positioned(
                  left: 342,
                  top: 318,
                  width: 164,
                  height: 116,
                  child: picture == null
                      ? const Icon(Icons.album, size: 100, color: Colors.white)
                      : Image(image: picture!, fit: BoxFit.contain, errorBuilder: (_, __, ___) => const Icon(Icons.album, size: 100, color: Colors.white)),
                ),
                Positioned(
                  left: 536,
                  top: 338,
                  width: 700,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 32)),
                    const Text('BD-ROM', style: TextStyle(fontSize: 20, color: Colors.white70)),
                  ]),
                ),
                Positioned(left: 384, top: 470, child: _icon(const ['icon_ms'], Icons.dns_outlined, 80)),
                const Positioned(left: 536, top: 492, child: Text('Search for Media Servers', style: TextStyle(color: Colors.white70))),
                const Positioned(right: 56, top: 40, child: Text('12/31  8:00 PM', style: TextStyle(fontSize: 24))),
              ]),
            ),
          ),
        ),
      );
}
