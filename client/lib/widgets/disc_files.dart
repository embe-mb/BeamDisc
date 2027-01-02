import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../api.dart';
import '../settings.dart';
import '../input/focus_glow.dart';
import 'disc_document.dart';
import 'disc_viewer.dart';

/// A DVD's picture for the player, which is a video still: BeamDisc's own
/// player reads it. Kept while the app runs; null if it can't be read.
Future<Uint8List?> jacketPicture(BeamDiscApi api, DiscExtra e) => _jackets[e.url] ??= _readJacket(api, e).then((b) {
      if (b == null) _jackets.remove(e.url);
      return b;
    });
final _jackets = <String, Future<Uint8List?>>{};

Future<Uint8List?> _readJacket(BeamDiscApi api, DiscExtra e) async {
  final player = Player(configuration: const PlayerConfiguration(logLevel: MPVLogLevel.error));
  try {
    final mpv = player.platform as NativePlayer;
    await mpv.setProperty('keep-open', 'yes');
    // Nothing is shown, and Android has no video at all without a surface.
    await mpv.setProperty('vo', 'null');
    // (Off until something shows it: here only a picture is taken.)
    await mpv.setProperty('vid', 'auto');
    final ready = player.stream.width.firstWhere((w) => (w ?? 0) > 0).timeout(const Duration(seconds: 15));
    await player.open(Media(e.url, httpHeaders: api.authHeaders), play: false);
    await ready;
    for (var i = 0; i < 20; i++) {
      final b = await player.screenshot(format: 'image/png');
      if (b != null && b.isNotEmpty) return b;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return null;
  } on Object {
    return null;
  } finally {
    await player.dispose();
  }
}

/// "3 pictures · 1 document"
String filesSummary(List<DiscExtra> files) {
  String? n(ExtraKind k, String one, String many) {
    final c = files.where((e) => e.kind == k).length;
    return c == 0 ? null : '$c ${c == 1 ? one : many}';
  }

  return [n(ExtraKind.image, 'picture', 'pictures'), n(ExtraKind.document, 'document', 'documents'), n(ExtraKind.video, 'clip', 'clips')]
      .nonNulls
      .join(' · ');
}

/// What a file is called on the page: its name without the ending, and the
/// language's folder it's in when the disc has it in several.
String fileLabel(DiscExtra e) {
  final dot = e.name.lastIndexOf('.');
  final name = (dot > 0 ? e.name.substring(0, dot) : e.name).replaceAll('_', ' ');
  final lang = e.folder.split('/').lastWhere((p) => RegExp(r'^[A-Za-z]{2}$').hasMatch(p), orElse: () => '');
  return lang.isEmpty ? name : '$name (${lang.toUpperCase()})';
}

/// Save a disc's file where the user says; on Android, in Downloads.
Future<void> saveDiscFile(BuildContext context, BeamDiscApi api, DiscExtra e) async {
  final say = ScaffoldMessenger.of(context);
  try {
    if (Platform.isAndroid) {
      final b = await api.extra(e);
      final place =
          await const MethodChannel('app.beamdisc.beamdisc/android_tv').invokeMethod<String>('saveDownload', {'name': e.name, 'data': b});
      say.showSnackBar(SnackBar(content: Text('Saved ${e.name} in ${place ?? 'Downloads'}')));
      return;
    }
    final at = await getSaveLocation(suggestedName: e.name);
    if (at == null) return;
    await File(at.path).writeAsBytes(await api.extra(e), flush: true);
    say.showSnackBar(SnackBar(content: Text('Saved ${e.name}')));
  } on Object {
    say.showSnackBar(SnackBar(content: Text("${e.name} couldn't be saved")));
  }
}

/// The pictures, documents and clips in a DVD's DVD-ROM part.
class DiscFilesPage extends StatelessWidget {
  const DiscFilesPage({super.key, required this.api, required this.title, required this.files, required this.ui});
  final BeamDiscApi api;
  final String title;
  final List<DiscExtra> files;

  /// On a TV nothing is saved: there may be nowhere to, and nothing to open
  /// it with. Documents are shown there and on a phone; a computer has its own
  /// programs for them.
  final UiMode ui;

  @override
  Widget build(BuildContext context) {
    final canSave = ui != UiMode.tv, shows = ui != UiMode.desktop;
    List<DiscExtra> of(ExtraKind k) => files.where((e) => e.kind == k).toList();
    final images = of(ExtraKind.image), documents = of(ExtraKind.document), videos = of(ExtraKind.video);
    Widget head(String s) => SliverToBoxAdapter(
        child: Padding(padding: const EdgeInsets.fromLTRB(24, 20, 24, 12), child: Text(s, style: Theme.of(context).textTheme.titleMedium)));
    Widget rows(List<DiscExtra> list, IconData icon, void Function(DiscExtra) tap) => SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 420, mainAxisExtent: 60),
            itemCount: list.length,
            itemBuilder: (c, i) => Material(
              type: MaterialType.transparency,
              child: ListTile(
                autofocus: i == 0 && images.isEmpty && identical(list, documents.isEmpty ? videos : documents),
                leading: Icon(icon),
                title: Text(fileLabel(list[i]), maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(_size(list[i].size)),
                onTap: () => tap(list[i]),
              ),
            ),
          ),
        );
    return Scaffold(
      appBar: AppBar(title: Text('DVD-ROM: $title')),
      body: CustomScrollView(slivers: [
        if (images.isNotEmpty) ...[
          head('Pictures'),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 240, mainAxisSpacing: 16, crossAxisSpacing: 16, childAspectRatio: 1.12),
              itemCount: images.length,
              itemBuilder: (c, i) => InkWell(
                autofocus: i == 0,
                // (The frame is around the picture alone.)
                focusColor: Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                onTap: () => showViewer(
                  c,
                  count: images.length,
                  at: i,
                  name: (n) => fileLabel(images[n]),
                  show: (_, n) => ViewerPicture(NetworkImage(images[n].url, headers: api.authHeaders)),
                  save: canSave ? (c, n) => saveDiscFile(c, api, images[n]) : null,
                ),
                child: Column(children: [
                  Expanded(
                    child: GlowHere(
                      radius: 8,
                      child: Container(
                        width: double.infinity,
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(8)),
                        child: Image(
                          image: ResizeImage(NetworkImage(images[i].url, headers: api.authHeaders), width: 480, policy: ResizeImagePolicy.fit),
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, color: Colors.white38),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 8, 4, 2),
                    child: Text(fileLabel(images[i]), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ]),
              ),
            ),
          ),
        ],
        if (documents.isNotEmpty) ...[
          head(shows ? 'Documents' : 'Documents to save and print'),
          rows(documents, Icons.picture_as_pdf_outlined, 
              (e) => shows
                  ? Navigator.push(
                      context, MaterialPageRoute<void>(builder: (_) => DiscDocumentPage(api: api, file: e, tv: ui == UiMode.tv)))
                  : saveDiscFile(context, api, e)),
        ],
        if (videos.isNotEmpty) ...[
          head('Clips'),
          rows(videos, Icons.movie_outlined,
              (e) => _showClip(context, e, canSave)),
        ],
        SliverToBoxAdapter(child: SizedBox(height: 24 + MediaQuery.paddingOf(context).bottom)),
      ]),
    );
  }

  void _showClip(BuildContext context, DiscExtra e, bool canSave) {
    final clip = GlobalKey<_ClipViewState>();
    showViewer(
      context,
      count: 1,
      name: (_) => fileLabel(e),
      show: (_, __) => _ClipView(key: clip, api: api, file: e),
      save: canSave ? (c, _) => saveDiscFile(c, api, e) : null,
      onOk: () => clip.currentState?.playOrPause(),
    );
  }

  static String _size(int b) => b >= 1 << 20 ? '${(b / (1 << 20)).toStringAsFixed(1)} MB' : '${(b / 1024).ceil()} KB';
}

/// A clip, with where it is under it. OK or a click pauses it.
class _ClipView extends StatefulWidget {
  const _ClipView({super.key, required this.api, required this.file});
  final BeamDiscApi api;
  final DiscExtra file;

  @override
  State<_ClipView> createState() => _ClipViewState();
}

class _ClipViewState extends State<_ClipView> {
  late final _player = Player(configuration: const PlayerConfiguration(logLevel: MPVLogLevel.error));
  late final _video = VideoController(_player);
  final _subs = <StreamSubscription<Object?>>[];
  double? _aspect;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _subs.add(_player.stream.videoParams.listen((p) {
      final w = p.dw ?? 0, h = p.dh ?? 0;
      if (mounted && w > 0 && h > 0) setState(() => _aspect = w / h);
    }));
    _subs.add(_player.stream.error.listen((_) {
      if (mounted && _aspect == null) setState(() => _failed = true);
    }));
    // (For the button's picture.)
    _subs.add(_player.stream.playing.listen((_) {
      if (mounted) setState(() {});
    }));
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      await (_player.platform as NativePlayer).setProperty('keep-open', 'yes');
      await _player.open(Media(widget.file.url, httpHeaders: widget.api.authHeaders));
    } on Object {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    super.dispose();
  }

  Future<void> playOrPause() async {
    if (_failed) return;
    final p = _player.state;
    if (p.playing && !p.completed) return _player.pause();
    // At the end, it starts over.
    if (p.completed || p.duration - p.position < const Duration(milliseconds: 300)) await _player.seek(Duration.zero);
    await _player.play();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return const Text("This clip can't be played", style: TextStyle(color: Colors.white70));
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Flexible(
        // These are small; larger than this they are only blurred.
        child: ViewerFrame(
          size: Size(720 * (_aspect ?? 4 / 3), 720),
          child: Video(controller: _video, controls: NoVideoControls, fill: Colors.black),
        ),
      ),
      const SizedBox(height: 14),
      SizedBox(
        width: 420,
        child: StreamBuilder<Object?>(
          stream: _player.stream.position,
          builder: (_, __) {
            final p = _player.state, all = p.duration.inMilliseconds;
            return Row(spacing: 12, children: [
              Icon(p.playing && !p.completed ? Icons.pause : Icons.play_arrow, color: Colors.white),
              Expanded(
                child: LinearProgressIndicator(
                  value: all == 0 ? 0 : (p.position.inMilliseconds / all).clamp(0, 1),
                  color: Colors.white,
                  backgroundColor: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ]);
          },
        ),
      ),
    ]);
  }
}
