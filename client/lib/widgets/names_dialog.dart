import 'package:flutter/material.dart';

import '../api.dart';
import '../disc_names.dart';
import '../input/arrow_focus.dart';
import '../metadata/disc_db.dart';

/// Names for a disc's extras, episodes, and audio and subtitle tracks. Kept
/// on the server, for everyone.
class NamesDialog extends StatefulWidget {
  const NamesDialog({super.key, required this.api, required this.disc, required this.structure, this.lookUp = lookUpNames});
  final BeamDiscApi api;
  final Disc disc;
  final DiscStructure structure;
  final Future<DiscNames> Function(BeamDiscApi, Disc, DiscStructure) lookUp;

  @override
  State<NamesDialog> createState() => _NamesDialogState();
}

class _NamesDialogState extends State<NamesDialog> {
  final _c = <String, TextEditingController>{};
  final _saveButton = FocusNode();
  bool _busy = false;
  String? _error;
  String? _told;

  DiscStructure get _s => widget.structure;
  DiscNames get _names => _s.names ?? const DiscNames();

  /// The film and what's long enough to be an extra, and anything that has
  /// a name already.
  late final List<DiscTitle> _titles = [
    for (final t in _s.titles)
      if (t.cls == TitleClass.main || t.cls == TitleClass.extra || _names[DiscNames.titleKey(t)] != null) t
  ];

  TextEditingController _of(String key) => _c[key] ??= TextEditingController(text: _names.own[key] ?? '');

  @override
  void dispose() {
    _saveButton.dispose();
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = _told = null;
    });
    try {
      await f();
    } on ApiException catch (e) {
      _error = e.message;
    } on DiscDbException catch (e) {
      _error = e.message;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() => _run(() async {
        final own = {..._names.own};
        for (final e in _c.entries) {
          final v = cleanName(e.value.text);
          v.isEmpty ? own.remove(e.key) : own[e.key] = v;
        }
        _s.names = await widget.api.saveNames(widget.disc, own);
        if (mounted) Navigator.pop(context, true);
      });

  Future<void> _lookUp() => _run(() async {
        final n = _s.names = await widget.lookUp(widget.api, widget.disc, _s);
        final chapters = n.found.keys.where(DiscNames.isChapter).length;
        final k = n.found.length - chapters;
        String of(int n, String what) => '$n $what${n == 1 ? '' : 's'}';
        _told = !n.listed
            ? "TheDiscDB doesn't have this disc."
            : k + chapters == 0
                ? 'TheDiscDB has this disc, but no names for it yet.'
                : k == 0
                    ? 'Found ${of(chapters, 'chapter name')}, shown while playing.'
                    : 'Found ${of(k, 'name')}, shown in grey${chapters == 0 ? '' : ', and ${of(chapters, 'chapter name')}, shown while playing'}. '
                        'Yours are used where you give one.';
      });

  static String _length(double seconds) {
    final d = Duration(seconds: seconds.round());
    final h = d.inHours, m = d.inMinutes % 60, s = '${d.inSeconds % 60}'.padLeft(2, '0');
    return h == 0 ? '$m:$s' : '$h:${'$m'.padLeft(2, '0')}:$s';
  }

  Widget _field(String key, String label) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextField(
          controller: _of(key),
          // With a remote or gamepad, Save would be below every other box.
          onSubmitted: (_) => _saveButton.requestFocus(),
          decoration: InputDecoration(
            labelText: label,
            hintText: _names.found[key],
            // What's found shows even while the box is empty.
            floatingLabelBehavior: _names.found[key] == null ? null : FloatingLabelBehavior.always,
            border: const OutlineInputBorder(),
          ),
        ),
      );

  Widget _title(DiscTitle t) {
    final main = _s.mainTitle?.n == t.n;
    final name = _names[DiscNames.titleKey(t)];
    final number = _s.isBluray ? 'Playlist ${'${t.n}'.padLeft(5, '0')}' : 'Title ${t.n}';
    return OpeningTile(
      builder: (opened) => ExpansionTile(
        key: ValueKey(t.n),
        onExpansionChanged: opened,
        initiallyExpanded: main || _titles.length == 1,
        shape: const Border(),
        collapsedShape: const Border(),
        title: Text(name ?? (main ? 'Main feature' : number)),
        subtitle: Text([if (name != null || main) number, _length(t.seconds)].join(' · ')),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          if (!main) _field(DiscNames.titleKey(t), 'Name'),
          for (final (type, tracks) in [('audio', t.audio), ('sub', t.subs)])
            for (final (i, label) in plainLabels(tracks, type).indexed)
              if (DiscNames.trackKey(t, type, tracks[i].id) case final key?)
                _field(
                    key,
                    [
                      type == 'audio' ? 'Audio' : 'Subtitles',
                      label,
                      if (type == 'audio' && tracks[i].sound.isNotEmpty) tracks[i].sound,
                    ].join(' · ')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return AlertDialog(
      title: const Text('Name tracks and extras'),
      contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
      content: SizedBox(
        width: 600,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text('Say what a track or extra is, such as "Director\'s commentary". Everyone on this server sees it. '
                  'Leave a box empty to keep the usual name.\n'
                  '${_s.isBluray || widget.disc.meta.tmdb == null ? 'Looking it up sends TheDiscDB a number made from the sizes of its files.' : 'Looking it up sends TheDiscDB a number made from the sizes of its files and, if that finds nothing, '
                      'TMDB\'s number for what\'s on it.'}', style: t.textTheme.bodySmall),
            ),
            const SizedBox(height: 4),
            if (_titles.isEmpty)
              const Padding(padding: EdgeInsets.all(16), child: Text('There is nothing to name on this disc.')),
            for (final x in _titles) _title(x),
          ]),
        ),
      ),
      actions: [
        if (_error ?? _told case final said?)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(said, style: t.textTheme.bodySmall?.copyWith(color: _error != null ? t.colorScheme.error : null)),
          ),
        TextButton(onPressed: _busy ? null : _lookUp, child: const Text('Look up on TheDiscDB')),
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(focusNode: _saveButton, onPressed: _busy ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
