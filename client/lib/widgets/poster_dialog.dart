
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../metadata/art_choices.dart';
import '../posters.dart';

/// Choose a title's poster, logo or disc art: one TMDB or fanart.tv has, a picture file, one from a web address, or the
/// usual one again. Pops true once saved.
class PosterDialog extends StatefulWidget {
  const PosterDialog(
      {super.key, required this.api, required this.discs, this.picture = Picture.poster, this.canPickFile = true,
      this.choices = artChoices});
  final BeamDiscApi api;

  final Picture picture;

  /// Every disc that gets the picture. The first one's is shown.
  final List<Disc> discs;

  /// What there is to choose from online.
  final Future<(List<ArtChoice>, List<String>)> Function(Picture kind, Disc d) choices;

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

  /// Null while still asking.
  List<ArtChoice>? _choices;
  List<String> _problems = const [];
  ArtChoice? _chosen;
  final _saveButton = FocusNode();

  @override
  void initState() {
    super.initState();
    _look();
  }

  Future<void> _look() async {
    List<ArtChoice> found = const [];
    List<String> problems;
    try {
      (found, problems) = await widget.choices(_kind, widget.discs.first);
    } on Exception {
      problems = const ["Couldn't look for pictures."];
    }
    if (mounted) {
      setState(() {
        _choices = found;
        _problems = problems;
      });
    }
  }

  Future<void> _choose(ArtChoice c) async {
    await _run(() async {
      final data = await preparePicture(await fetchPicture(c.full));
      if (mounted) {
        setState(() {
          _picked = data;
          _chosen = c;
        });
      }
    });
    // With a remote or gamepad, Save would be below every other picture.
    if (!mounted || !identical(_chosen, c)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _saveButton.requestFocus();
    });
  }

  Widget _gallery(ThemeData t, double height) {
    final note = t.textTheme.bodySmall?.copyWith(color: Colors.white60);
    final all = _choices;
    if (all == null) {
      return SizedBox(height: height, child: const Center(child: CircularProgressIndicator()));
    }
    final logo = _kind == Picture.logo;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
          all.isEmpty
              ? _problems.isEmpty ? 'TMDB and fanart.tv have no pictures of this.' : 'No pictures to choose from.'
              : all.length == 1 ? '1 picture to choose from' : '${all.length} pictures to choose from',
          style: t.textTheme.titleSmall),
      for (final p in _problems) Padding(padding: const EdgeInsets.only(top: 4), child: Text(p, style: note)),
      if (all.isNotEmpty) ...[
        const SizedBox(height: 10),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: height),
          child: GridView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.all(4),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: logo ? 170 : 120,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: switch (_kind) { Picture.poster || Picture.showPoster => 0.56, Picture.logo => 1.35, Picture.discArt => 0.8 },
            ),
            itemCount: all.length,
            itemBuilder: (_, i) => _tile(t, all[i]),
          ),
        ),
      ],
    ]);
  }

  Widget _tile(ThemeData t, ArtChoice c) => Semantics(
        button: true,
        selected: identical(c, _chosen),
        label: c.label,
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          focusColor: t.colorScheme.primary.withValues(alpha: 0.45),
          onTap: _busy ? null : () => _choose(c),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Column(children: [
              Expanded(
                child: Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    // A middle grey, for logos drawn in black as well as white.
                    color: _kind == Picture.logo ? const Color(0xFF6B7280) : const Color(0xFF16181D),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  foregroundDecoration: identical(c, _chosen)
                      ? BoxDecoration(
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: t.colorScheme.primary, width: 3))
                      : null,
                  clipBehavior: Clip.antiAlias,
                  padding: EdgeInsets.all(_kind == Picture.logo ? 8 : 0),
                  child: Image.network(
                    c.thumb,
                    fit: _kind == Picture.poster || _kind == Picture.showPoster ? BoxFit.cover : BoxFit.contain,
                    cacheWidth: 300,
                    errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, color: Colors.white30),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(c.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.textTheme.labelSmall?.copyWith(color: Colors.white60)),
            ]),
          ),
        ),
      );

  DiscMeta get _meta => widget.discs.first.meta;
  Picture get _kind => widget.picture;

  @override
  void dispose() {
    _url.dispose();
    _saveButton.dispose();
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
        if (mounted) {
          setState(() {
            _picked = data;
            _chosen = null;
          });
        }
      });

  Future<void> _fetch() => _run(() async {
        final data = await preparePicture(await fetchPicture(_url.text));
        if (mounted) {
          setState(() {
            _picked = data;
            _chosen = null;
          });
        }
      });

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (!mounted || text == null || text.isEmpty) return;
    _url.text = text;
    await _fetch();
  }

  Future<void> _save() => _run(() async {
        await widget.api.savePicture(_kind, widget.discs, _picked!);
        if (mounted) Navigator.pop(context, true);
      });

  Future<void> _original() => _run(() async {
        for (final d in widget.discs) {
          await widget.api.clearPicture(_kind, d);
        }
        if (mounted) Navigator.pop(context, true);
      });

  Widget _preview() {
    final ImageProvider? image = _picked != null
        ? ResizeImage.resizeIfNeeded(600, null, MemoryImage(_picked!))
        : shownPicture(_kind, _meta);
    return AspectRatio(
      aspectRatio: switch (_kind) { Picture.poster || Picture.showPoster => 2 / 3, Picture.logo => 16 / 9, Picture.discArt => 1 },
      child: Container(
        decoration: BoxDecoration(color: const Color(0xFF16181D), borderRadius: BorderRadius.circular(8)),
        clipBehavior: Clip.antiAlias,
        child: image == null
            ? const Icon(Icons.image_outlined, size: 48, color: Colors.white30)
            : Image(
                image: image,
                fit: _kind == Picture.logo ? BoxFit.contain : BoxFit.cover,
                errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, size: 48, color: Colors.white30),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final fields = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      _gallery(t, MediaQuery.sizeOf(context).height < 700 ? 230 : 330),
      const SizedBox(height: 20),
      Text('Or use your own', style: t.textTheme.titleSmall),
      const SizedBox(height: 10),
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
      Text(
          switch (_kind) {
            Picture.poster || Picture.showPoster => 'JPEG, PNG, WebP, GIF or BMP. Tall pictures (2:3) fit best; others are cropped to fit.',
            Picture.logo => 'A PNG or WebP with a see-through background looks best.',
            Picture.discArt => 'A square picture of the disc, such as a scan. It\'s cut round for you.',
          },
          style: t.textTheme.bodySmall?.copyWith(color: Colors.white60)),
      if (_meta.own(_kind) != null) ...[
        const SizedBox(height: 12),
        TextButton.icon(
          onPressed: _busy ? null : _original,
          icon: const Icon(Icons.restore),
          label: Text(switch (_kind) {
            _ when _meta.local(_kind) != null => "Use the picture in the disc's folder again",
            Picture.poster when _meta.poster != null => 'Use the TMDB poster again',
            Picture.showPoster when _meta.showPoster != null => 'Use the TMDB poster again',
            Picture.logo when (_meta.logo ?? _meta.fanartLogo) != null => 'Use the usual logo again',
            Picture.discArt when _meta.discArt != null => 'Use the usual picture again',
            _ => 'Remove this picture',
          }),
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
      title: Text(switch (_kind) {
        Picture.poster => widget.discs.first.set?.season == null ? 'Change poster' : 'Change season poster',
        Picture.showPoster => 'Change show poster',
        Picture.logo => 'Change logo',
        Picture.discArt => 'Change disc art',
      }),
      content: SizedBox(
        width: 820,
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
        FilledButton(focusNode: _saveButton, onPressed: _busy || _picked == null ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
