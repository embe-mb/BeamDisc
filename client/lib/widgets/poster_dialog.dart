
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../posters.dart';

/// Choose a title's poster: a picture file, one from a web address, or the
/// film database's again. Pops true once saved.
class PosterDialog extends StatefulWidget {
  const PosterDialog({super.key, required this.api, required this.discs, this.canPickFile = true});
  final BeamDiscApi api;

  /// Every disc that gets the poster. The first one's is shown.
  final List<Disc> discs;

  /// A TV has no files to choose from, only an address to type.
  final bool canPickFile;

  @override
  State<PosterDialog> createState() => _PosterDialogState();
}

class _PosterDialogState extends State<PosterDialog> {
  final _url = TextEditingController();
  Uint8List? _picked;
  String? _error;
  bool _busy = false;

  DiscMeta get _meta => widget.discs.first.meta;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() f) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      await f();
    } on PosterException catch (e) {
      error = e.message;
    } on ApiException catch (e) {
      error = e.message;
    } on PlatformException {
      error = "This device couldn't open a file chooser. Use a web address instead.";
    } on MissingPluginException {
      error = "This device couldn't open a file chooser. Use a web address instead.";
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _error = error;
      });
    }
  }

  Future<void> _file() => _run(() async {
        final f = await openFile(acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Pictures',
            extensions: ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'],
            mimeTypes: ['image/*'],
          ),
        ]);
        if (f == null) return;
        if (await f.length() > 100 * 1024 * 1024) throw PosterException('That picture is too large.');
        final data = await preparePicture(await f.readAsBytes());
        if (mounted) setState(() => _picked = data);
      });

  Future<void> _fetch() => _run(() async {
        final data = await preparePicture(await fetchPicture(_url.text));
        if (mounted) setState(() => _picked = data);
      });

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (!mounted || text == null || text.isEmpty) return;
    _url.text = text;
    await _fetch();
  }

  Future<void> _save() => _run(() async {
        await widget.api.savePoster(widget.discs, _picked!);
        if (mounted) Navigator.pop(context, true);
      });

  Future<void> _original() => _run(() async {
        for (final d in widget.discs) {
          await widget.api.clearPoster(d);
        }
        if (mounted) Navigator.pop(context, true);
      });

  Widget _preview() {
    final ImageProvider? image = _picked != null
        ? ResizeImage.resizeIfNeeded(600, null, MemoryImage(_picked!))
        : posterImage(_meta, size: 'w500');
    return AspectRatio(
      aspectRatio: 2 / 3,
      child: Container(
        decoration: BoxDecoration(color: const Color(0xFF16181D), borderRadius: BorderRadius.circular(8)),
        clipBehavior: Clip.antiAlias,
        child: image == null
            ? const Icon(Icons.image_outlined, size: 48, color: Colors.white30)
            : Image(
                image: image,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, size: 48, color: Colors.white30),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final fields = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      if (widget.canPickFile) ...[
        OutlinedButton.icon(
            onPressed: _busy ? null : _file, icon: const Icon(Icons.folder_open), label: const Text('Choose a picture…')),
        const SizedBox(height: 20),
      ],
      TextField(
        controller: _url,
        keyboardType: TextInputType.url,
        onSubmitted: (_) => _fetch(),
        decoration: InputDecoration(
          labelText: widget.canPickFile ? 'Or a picture\'s web address' : 'A picture\'s web address',
          hintText: 'https://…',
          border: const OutlineInputBorder(),
          suffixIcon: IconButton(tooltip: 'Paste', icon: const Icon(Icons.content_paste), onPressed: _busy ? null : _paste),
        ),
      ),
      const SizedBox(height: 8),
      TextButton(onPressed: _busy ? null : _fetch, child: const Text('Get picture')),
      const SizedBox(height: 8),
      Text('JPEG, PNG, WebP, GIF or BMP. Tall pictures (2:3) fit best; others are cropped to fit.',
          style: t.textTheme.bodySmall?.copyWith(color: Colors.white60)),
      if (_meta.cover != null) ...[
        const SizedBox(height: 12),
        TextButton.icon(
          onPressed: _busy ? null : _original,
          icon: const Icon(Icons.restore),
          label: Text(_meta.poster != null ? 'Use the TMDB poster again' : 'Remove this picture'),
        ),
      ],
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(_error!, style: TextStyle(color: t.colorScheme.error)),
        ),
    ]);
    final wide = MediaQuery.sizeOf(context).width >= 620;
    return AlertDialog(
      title: const Text('Change poster'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: wide
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 190, child: _preview()),
                  const SizedBox(width: 24),
                  Expanded(child: fields),
                ])
              : Column(children: [SizedBox(width: 140, child: _preview()), const SizedBox(height: 20), fields]),
        ),
      ),
      actions: [
        if (_busy) const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy || _picked == null ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
