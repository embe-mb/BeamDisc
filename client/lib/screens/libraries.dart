import 'package:flutter/material.dart';

import '../api.dart';

/// Admins: the server's libraries, each a folder of discs under a name.
class LibrariesScreen extends StatefulWidget {
  const LibrariesScreen({super.key, required this.api});
  final BeamDiscApi api;

  @override
  State<LibrariesScreen> createState() => _LibrariesScreenState();
}

class _LibrariesScreenState extends State<LibrariesScreen> {
  List<Library>? _libraries;
  String? _error;

  /// Whether anything changed (the shelf then waits for the scan).
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final l = await widget.api.libraries();
      if (mounted) setState(() => _libraries = l);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _edit([Library? lib]) async {
    final saved = await showDialog<bool>(context: context, builder: (_) => _LibraryDialog(api: widget.api, library: lib));
    if (saved == true) {
      _changed = true;
      await _load();
    }
  }

  Future<void> _remove(Library lib) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove "${lib.name}"?'),
        content: const Text('Its discs leave the shelf, and everything BeamDisc worked out about them is '
            "deleted: film information, artwork links, chapters, languages and everyone's watched marks. "
            'The disc images and folders themselves are not touched.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.removeLibrary(lib.id);
      _changed = true;
      await _load();
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final libs = _libraries;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Libraries')),
        // With no libraries yet, the page's own button is the only one.
        floatingActionButton: libs == null || libs.isEmpty
            ? null
            : FloatingActionButton.extended(
                onPressed: () => _edit(),
                icon: const Icon(Icons.create_new_folder_outlined),
                label: const Text('Add library'),
              ),
        body: libs == null
            ? Center(child: _error != null ? Text(_error!) : const CircularProgressIndicator())
            : libs.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.video_library_outlined, size: 56, color: t.colorScheme.onSurfaceVariant),
                        const SizedBox(height: 12),
                        const Text('No libraries yet', style: TextStyle(fontSize: 18)),
                        const SizedBox(height: 8),
                        const SizedBox(
                          width: 420,
                          child: Text(
                            'A library is a folder on the server with your disc images (.iso) or disc folders '
                            '(VIDEO_TS or BDMV) in it, shown under a name like "Films", "Anime" or "Kids".',
                            textAlign: TextAlign.center,
                          ),
                        ),
                        const SizedBox(height: 20),
                        FilledButton.icon(
                          autofocus: true,
                          onPressed: () => _edit(),
                          icon: const Icon(Icons.create_new_folder_outlined),
                          label: const Text('Add a library'),
                        ),
                      ]),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                    children: [
                      for (final l in libs)
                        Card(
                          child: ListTile(
                            leading: const Icon(Icons.video_library_outlined),
                            title: Text(l.name),
                            subtitle: Text('${l.path ?? ''}\n${l.discCount} disc${l.discCount == 1 ? '' : 's'}'),
                            isThreeLine: true,
                            onTap: () => _edit(l),
                            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                              IconButton(tooltip: 'Edit', onPressed: () => _edit(l), icon: const Icon(Icons.edit_outlined)),
                              IconButton(
                                tooltip: 'Remove',
                                onPressed: () => _remove(l),
                                icon: Icon(Icons.delete_outline, color: t.colorScheme.error),
                              ),
                            ]),
                          ),
                        ),
                    ],
                  ),
      ),
    );
  }
}

class _LibraryDialog extends StatefulWidget {
  const _LibraryDialog({required this.api, this.library});
  final BeamDiscApi api;
  final Library? library;

  @override
  State<_LibraryDialog> createState() => _LibraryDialogState();
}

class _LibraryDialogState extends State<_LibraryDialog> {
  late final _name = TextEditingController(text: widget.library?.name ?? '');
  late final _path = TextEditingController(text: widget.library?.path ?? '');
  bool _busy = false;
  String? _error;

  bool get _isNew => widget.library == null;

  Future<void> _browse() async {
    final picked = await showDialog<String>(
      context: context,
      builder: (_) => FolderPicker(api: widget.api, start: _path.text.trim().isEmpty ? null : _path.text.trim()),
    );
    if (picked == null) return;
    setState(() {
      _path.text = picked;
      // Suggest the folder's own name.
      if (_name.text.trim().isEmpty) {
        final parts = picked.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty).toList();
        if (parts.isNotEmpty && !parts.last.endsWith(':')) _name.text = parts.last;
      }
    });
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final path = _path.text.trim();
    if (name.isEmpty || path.isEmpty) return setState(() => _error = 'Give the library a name and a folder.');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final l = widget.library;
      if (l == null) {
        await widget.api.addLibrary(name, path);
      } else {
        await widget.api.updateLibrary(l.id, name: name == l.name ? null : name, path: path == l.path ? null : path);
      }
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      setState(() {
        _busy = false;
        _error = e.message.isEmpty ? 'Not saved' : e.message[0].toUpperCase() + e.message.substring(1);
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _path.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(_isNew ? 'Add library' : 'Edit library'),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: TextField(
                  controller: _path,
                  enabled: !_busy,
                  decoration: const InputDecoration(labelText: 'Folder on the server', hintText: r'G:\Discs\Films'),
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: OutlinedButton.icon(
                  autofocus: _isNew,
                  onPressed: _busy ? null : _browse,
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Browse'),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            TextField(
              controller: _name,
              enabled: !_busy,
              decoration: const InputDecoration(labelText: 'Name', hintText: 'Films, Anime, Kids…'),
              onSubmitted: (_) => _save(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _busy ? null : _save, child: Text(_isNew ? 'Add' : 'Save')),
        ],
      );
}

/// Walk the server's folders and choose one.
class FolderPicker extends StatefulWidget {
  const FolderPicker({super.key, required this.api, this.start});
  final BeamDiscApi api;
  final String? start;

  @override
  State<FolderPicker> createState() => _FolderPickerState();
}

class _FolderPickerState extends State<FolderPicker> {
  FolderListing? _listing;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _open(widget.start);
  }

  Future<void> _open(String? path) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final l = await widget.api.browse(path);
      if (mounted) setState(() => _listing = l);
    } on ApiException catch (e) {
      // A typed-in folder that doesn't exist: start from the drives.
      if (path != null && _listing == null) return _open(null);
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _join(String base, String name) {
    final sep = base.contains('\\') || RegExp(r'^[A-Za-z]:').hasMatch(base) ? '\\' : '/';
    return base.endsWith(sep) ? '$base$name' : '$base$sep$name';
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final l = _listing;
    final here = l?.path;
    return AlertDialog(
      title: const Text('Choose a folder'),
      contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
      content: SizedBox(
        width: 520,
        height: 420,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(here ?? 'This server', style: t.textTheme.titleSmall, maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
          const SizedBox(height: 8),
          const Divider(height: 1),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!))
                    : ListView(children: [
                        if (l?.parent != null)
                          ListTile(
                            leading: const Icon(Icons.arrow_upward),
                            title: const Text('Up'),
                            onTap: () => _open(l!.parent!.isEmpty ? null : l.parent),
                          ),
                        for (final d in l?.dirs ?? const <String>[])
                          ListTile(
                            leading: Icon(here == null ? Icons.storage : Icons.folder_outlined),
                            title: Text(d),
                            onTap: () => _open(here == null ? d : _join(here, d)),
                          ),
                        if ((l?.dirs ?? const []).isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(24),
                            child: Text('No folders in here.', textAlign: TextAlign.center),
                          ),
                      ]),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: here == null ? null : () => Navigator.pop(context, here),
          child: const Text('Use this folder'),
        ),
      ],
    );
  }
}
