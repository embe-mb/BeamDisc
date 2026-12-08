import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../metadata/matcher.dart';
import '../metadata/regions.dart';
import '../metadata/title_guess.dart';
import '../metadata/tmdb.dart';
import '../settings.dart';
import '../tracks.dart';
import '../widgets/disc_case.dart';
import 'player.dart';

/// Start a disc. [fast] goes straight to the main film; otherwise the disc
/// plays as a player would play it (for DVDs, [start] overrides the
/// "When a DVD starts" setting).
/// Authentic Play plays the whole disc as a player would; Fast Play starts
/// the main film, or [resume]s where the user stopped. [start] is a
/// developer aid (BEAMDISC_DVD_START).
Future<void> playDisc(BuildContext context, BeamDiscApi api, Disc d,
    {bool fast = false, DvdStart? start, ResumePoint? resume}) async {
  if (d.encrypted && !await _confirmEncrypted(context, d)) return;
  final ui = await InterfacePrefs.effective();
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PlayerScreen(
          api: api,
          disc: d,
          dvdStart: start ?? DvdStart.wholeDisc,
          uiMode: ui,
          fastPlay: fast || resume != null,
          resume: resume)));
}

/// BeamDisc plays decrypted backups. An image still carrying CSS shows its
/// menus but can't play its titles, so say so before opening it.
Future<bool> _confirmEncrypted(BuildContext context, Disc d) async {
  final go = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      icon: const Icon(Icons.lock_outline),
      title: const Text('This disc is still encrypted'),
      content: Text('"${d.displayTitle}" was backed up without removing the DVD copy protection (CSS). '
          'BeamDisc plays decrypted backups only: its menus may appear, but the movie and '
          'extras will have no picture or sound.\n\n'
          'Back up the disc again with the protection removed, then rescan.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Open anyway')),
        FilledButton(autofocus: true, onPressed: () => Navigator.pop(c, false), child: const Text('OK')),
      ],
    ),
  );
  return go == true;
}

/// One disc: the film (poster, overview, credits), the disc itself (format,
/// size, what's on it), and the ways to play it.
class DiscPage extends StatefulWidget {
  const DiscPage({super.key, required this.api, required this.disc, this.ui = UiMode.desktop});
  final BeamDiscApi api;
  final Disc disc;

  /// Laid out for this interface: TV is larger and remote-driven, Mobile
  /// stacks everything in one column.
  final UiMode ui;

  @override
  State<DiscPage> createState() => _DiscPageState();
}

enum _Action { identify, edit, refresh, clear }

class _DiscPageState extends State<DiscPage> {
  DiscStructure? _structure;
  bool _busy = false;

  Disc get d => widget.disc;
  DiscMeta get m => d.meta;

  @override
  void initState() {
    super.initState();
    widget.api.meta(d).then((_) => _refresh(), onError: (_) {});
    widget.api.structure(d).then((s) {
      if (mounted) setState(() => _structure = s);
    });
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating, width: 480));
  }

  Future<void> _guarded(Future<void> Function() f) async {
    setState(() => _busy = true);
    try {
      await f();
    } on ApiException catch (e) {
      _toast(e.message);
    } on TmdbException catch (e) {
      _toast(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleWatched() => _guarded(() async {
        await widget.api.setWatched(d, !m.watched);
        _refresh();
      });

  Future<void> _action(_Action a) async {
    switch (a) {
      case _Action.identify:
        final tmdb = await tmdbClient();
        if (tmdb == null) return _toast('Add a TMDB API key in Settings to look films up.');
        if (!mounted) return;
        final pick = await showDialog<(int, DiscRegion)>(
            context: context, builder: (_) => _IdentifyDialog(tmdb: tmdb, disc: d));
        if (pick != null) {
          await _guarded(() async {
            await widget.api.saveMeta(d, await tmdb.details(pick.$1, region: pick.$2));
            _refresh();
          });
        }
        tmdb.close();
      case _Action.edit:
        final saved = await showDialog<bool>(
            context: context, builder: (_) => _EditDialog(api: widget.api, disc: d));
        if (saved == true) _refresh();
      case _Action.refresh:
        final tmdb = await tmdbClient();
        final id = m.tmdb;
        if (tmdb == null || id == null) return;
        // The same edition as before (North America if none was chosen).
        await _guarded(() async {
          await widget.api.saveMeta(d, await tmdb.details(id, region: regionFor(m.region)));
          _refresh();
          _toast('Updated from TMDB.');
        });
        tmdb.close();
      case _Action.clear:
        await _guarded(() async {
          // Marked as edited so automatic matching doesn't fill it straight back in.
          await widget.api.saveMeta(d, {'edited': '1'});
          _refresh();
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tv = widget.ui == UiMode.tv;
    final wide = widget.ui != UiMode.mobile && MediaQuery.sizeOf(context).width >= 760;
    final page = _page(wide, tv);
    // On a TV everything is larger, to read from across the room.
    if (!tv) return page;
    final mq = MediaQuery.of(context);
    return MediaQuery(data: mq.copyWith(textScaler: const TextScaler.linear(1.25)), child: page);
  }

  Widget _page(bool wide, bool tv) {
    final t = Theme.of(context);
    final side = tv ? 72.0 : wide ? 48.0 : 20.0;
    return Scaffold(
      backgroundColor: const Color(0xFF0E0F12),
      body: Stack(children: [
        if (m.backdrop != null) _backdrop(),
        SafeArea(
          child: CustomScrollView(slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                child: Row(children: [
                  IconButton(
                      tooltip: 'Back', icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context)),
                  const Spacer(),
                  if (_busy)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                    ),
                ]),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(side, wide ? 24 : 8, side, 32),
              sliver: SliverToBoxAdapter(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (wide)
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(width: tv ? 280 : 240, child: _poster()),
                      const SizedBox(width: 36),
                      Expanded(child: _heading(t)),
                    ])
                  else ...[
                    Center(child: SizedBox(width: 180, child: _poster())),
                    const SizedBox(height: 20),
                    _heading(t),
                  ],
                  const SizedBox(height: 32),
                  _discInfo(t, wide),
                  if (m.source == 'tmdb') ...[
                    const SizedBox(height: 28),
                    Text('Information for the ${regionFor(m.region).label} edition.',
                        style: t.textTheme.bodySmall?.copyWith(color: Colors.white54)),
                    const SizedBox(height: 4),
                    Text('Film information and artwork from TMDB. '
                        'This product uses the TMDB API but is not endorsed or certified by TMDB.',
                        style: t.textTheme.bodySmall?.copyWith(color: Colors.white38)),
                  ],
                ]),
              ),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _backdrop() => Positioned(
        top: 0,
        left: 0,
        right: 0,
        height: 520,
        child: ShaderMask(
          shaderCallback: (r) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x66FFFFFF), Color(0x00FFFFFF)],
          ).createShader(r),
          blendMode: BlendMode.dstIn,
          child: Image.network(
            tmdbImage(m.backdrop!, size: 'w1280'),
            fit: BoxFit.cover,
            alignment: Alignment.topCenter,
            frameBuilder: _fadeIn,
            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          ),
        ),
      );

  /// Artwork fades in once it has loaded (at once if it was already cached).
  static Widget _fadeIn(BuildContext _, Widget child, int? frame, bool sync) => AnimatedOpacity(
        opacity: frame == null ? 0 : 1,
        duration: sync ? Duration.zero : const Duration(milliseconds: 300),
        curve: Curves.easeOut,
        child: child,
      );

  Widget _poster() => AspectRatio(
        aspectRatio: 2 / 3,
        child: Container(
          decoration: BoxDecoration(
            color: d.kind == DiscKind.bluray ? const Color(0xFF0B3D91) : const Color(0xFF16181D),
            borderRadius: BorderRadius.circular(8),
            boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 24, offset: Offset(0, 8))],
          ),
          clipBehavior: Clip.antiAlias,
          child: m.poster == null
              ? Icon(Icons.album, size: 72, color: Colors.white.withValues(alpha: 0.25))
              : Image.network(tmdbImage(m.poster!, size: 'w500'),
                  fit: BoxFit.cover,
                  frameBuilder: _fadeIn,
                  errorBuilder: (_, __, ___) => Icon(Icons.album, size: 72, color: Colors.white.withValues(alpha: 0.25))),
        ),
      );

  Widget _heading(ThemeData t) {
    final facts = <String>[
      if (m.year != null) '${m.year}',
      if (m.runtime != null) _runtime(m.runtime!),
      if (m.certification != null) m.certification!,
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(d.displayTitle, style: t.textTheme.displaySmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w700)),
      if (m.originalTitle != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(m.originalTitle!, style: t.textTheme.titleMedium?.copyWith(color: Colors.white60)),
        ),
      const SizedBox(height: 10),
      Wrap(spacing: 14, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        _formatBadge(),
        for (final f in facts) Text(f, style: t.textTheme.titleMedium?.copyWith(color: Colors.white70)),
        if (m.rating != null)
          Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.star_rounded, size: 20, color: Color(0xFFF5C518)),
            const SizedBox(width: 4),
            Text(m.rating!, style: t.textTheme.titleMedium?.copyWith(color: Colors.white70)),
          ]),
        if (m.watched)
          Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.check_circle, size: 18, color: watchedGreen),
            const SizedBox(width: 4),
            Text('Watched', style: t.textTheme.titleSmall?.copyWith(color: Colors.white70)),
          ]),
      ]),
      if (m.genres != null) ...[
        const SizedBox(height: 8),
        Text(m.genres!, style: t.textTheme.bodyMedium?.copyWith(color: Colors.white54)),
      ],
      const SizedBox(height: 22),
      _buttons(t),
      if (m.tagline != null) ...[
        const SizedBox(height: 22),
        Text(m.tagline!, style: t.textTheme.titleMedium?.copyWith(color: Colors.white70, fontStyle: FontStyle.italic)),
      ],
      if (m.overview != null) ...[
        const SizedBox(height: 12),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Text(m.overview!, style: t.textTheme.bodyLarge?.copyWith(color: Colors.white.withValues(alpha: 0.85), height: 1.45)),
        ),
      ],
      if (!m.known) ...[
        const SizedBox(height: 16),
        Text(widget.api.isAdmin ? 'No film information yet. Use ⋮ › Identify to look it up, or Edit to fill it in.' : 'No film information yet.',
            style: t.textTheme.bodyMedium?.copyWith(color: Colors.white54)),
      ],
      const SizedBox(height: 16),
      for (final (label, value) in [('Director', m.director), ('Cast', m.cast), ('Studio', m.studio)])
        if (value != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text.rich(TextSpan(children: [
              TextSpan(text: '$label  ', style: const TextStyle(color: Colors.white54, fontWeight: FontWeight.w600)),
              TextSpan(text: value, style: const TextStyle(color: Colors.white70)),
            ])),
          ),
    ]);
  }

  /// Where Fast Play picks up: where the user stopped, unless they've
  /// since watched it to the end.
  ResumePoint? get _resume => m.watched ? null : m.resume;

  static String _clock(Duration d) {
    final h = d.inHours, mm = d.inMinutes % 60, ss = d.inSeconds % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(mm)}:${two(ss)}' : '$mm:${two(ss)}';
  }

  Widget _buttons(ThemeData t) {
    return Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
      FilledButton.icon(
        autofocus: true,
        style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18)),
        icon: const Icon(Icons.album),
        label: const Text('Authentic Play'),
        onPressed: () => playDisc(context, widget.api, d).then((_) => _refresh()),
      ),
      FilledButton.tonalIcon(
        style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18)),
        icon: const Icon(Icons.play_arrow),
        label: Text(_resume == null ? 'Fast Play' : 'Resume ${_clock(_resume!.position)}'),
        onPressed: () => playDisc(context, widget.api, d, fast: true, resume: _resume).then((_) => _refresh()),
      ),
      if (_resume != null)
        TextButton.icon(
          icon: const Icon(Icons.replay),
          label: const Text('Start over'),
          onPressed: () => playDisc(context, widget.api, d, fast: true).then((_) => _refresh()),
        ),
      IconButton.outlined(
        tooltip: m.watched ? 'Mark as unwatched' : 'Mark as watched',
        isSelected: m.watched,
        icon: const Icon(Icons.check),
        selectedIcon: const Icon(Icons.check_circle),
        onPressed: _busy ? null : _toggleWatched,
      ),
      // Film information is the admins' to change.
      if (widget.api.isAdmin)
      PopupMenuButton<_Action>(
        tooltip: 'More',
        icon: const Icon(Icons.more_vert),
        onSelected: _action,
        itemBuilder: (_) => [
          const PopupMenuItem(value: _Action.identify, child: ListTile(
              leading: Icon(Icons.search), title: Text('Identify…'), subtitle: Text('Find the film on TMDB'))),
          const PopupMenuItem(value: _Action.edit, child: ListTile(
              leading: Icon(Icons.edit_outlined), title: Text('Edit metadata…'))),
          if (m.tmdb != null)
            const PopupMenuItem(value: _Action.refresh, child: ListTile(
                leading: Icon(Icons.refresh), title: Text('Refresh from TMDB'))),
          if (m.known)
            const PopupMenuItem(value: _Action.clear, child: ListTile(
                leading: Icon(Icons.delete_outline), title: Text('Clear metadata'),
                subtitle: Text('Back to the name from the disc'))),
        ],
      ),
    ]);
  }

  Widget _formatBadge() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: d.kind == DiscKind.bluray ? const Color(0xFF1E6AE0) : const Color(0xFF3A3D46),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(d.kind.label,
            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 1.5)),
      );

  /// The disc itself: what the server read from its files and tables.
  Widget _discInfo(ThemeData t, bool wide) {
    final s = _structure;
    final mains = s?.titles.where((x) => x.cls == TitleClass.main).toList() ?? const <DiscTitle>[];
    mains.sort((a, b) => b.seconds.compareTo(a.seconds));
    final main = mains.firstOrNull;
    final extras = s?.titles.where((x) => x.cls == TitleClass.extra).length ?? 0;
    String langs(List<DiscTrack> tr) {
      final names = <String>[];
      for (final x in tr) {
        final n = languageName(x.lang);
        final note = x.note == 'commentary' ? '$n (commentary)' : n;
        if (!names.contains(note)) names.add(note);
      }
      return names.isEmpty ? 'None' : names.join(', ');
    }

    final rows = <(String, String)>[
      ('Format', switch (d.kind) {
        DiscKind.bluray => 'Blu-ray',
        DiscKind.dvdVideo => 'DVD-Video',
        DiscKind.dvdAudio => 'DVD-Audio',
        DiscKind.unknown => 'Unknown',
      }),
      ('Stored as', d.isFolder ? 'Disc folder' : 'ISO image'),
      if (d.size != null) ('Size', '${(d.size! / 1e9).toStringAsFixed(2)} GB'),
      ('Location', d.path),
      if (main != null) ('Main feature', '${_runtime((main.seconds / 60).round())}'
          '${s!.isBluray ? ' · playlist ${main.n.toString().padLeft(5, '0')}' : ' · title ${main.n}'}'),
      if (s != null) ('Titles', '${s.titles.length}${extras > 0 ? ' ($extras extras)' : ''}'),
      if (main != null) ('Audio', langs(main.audio)),
      if (main != null) ('Subtitles', langs(main.subs)),
      ('Added', _date(d.added)),
      if (d.encrypted) ('Protection', 'Still CSS-encrypted: back it up again without the protection'),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Disc', style: t.textTheme.titleLarge?.copyWith(color: Colors.white, fontWeight: FontWeight.w600)),
      const SizedBox(height: 12),
      Container(
        constraints: const BoxConstraints(maxWidth: 820),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(10)),
        child: Column(children: [
          for (final (k, v) in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: wide ? 150 : 110, child: Text(k, style: const TextStyle(color: Colors.white54))),
                Expanded(child: SelectableText(v, style: const TextStyle(color: Colors.white))),
              ]),
            ),
          if (s == null)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('Reading the disc…', style: TextStyle(color: Colors.white38)),
            ),
        ]),
      ),
    ]);
  }

  static String _runtime(int minutes) {
    final h = minutes ~/ 60, mm = minutes % 60;
    return h == 0 ? '${mm}m' : '${h}h ${mm.toString().padLeft(2, '0')}m';
  }

  static String _date(DateTime t) => '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
}

/// Search TMDB for the film; returns the chosen film's TMDB id and the
/// edition (region) to describe it for.
class _IdentifyDialog extends StatefulWidget {
  const _IdentifyDialog({required this.tmdb, required this.disc});
  final Tmdb tmdb;
  final Disc disc;

  @override
  State<_IdentifyDialog> createState() => _IdentifyDialogState();
}

class _IdentifyDialogState extends State<_IdentifyDialog> {
  late final TextEditingController _title;
  late final TextEditingController _year;
  List<TmdbResult>? _results;
  String? _error;
  bool _searching = false;
  // The disc's edition: what it was looked up for before, else North America.
  late DiscRegion _region = regionFor(widget.disc.meta.region);

  @override
  void initState() {
    super.initState();
    final g = guessTitle(widget.disc.path, fallback: widget.disc.title);
    _title = TextEditingController(text: widget.disc.meta.title ?? g.title);
    _year = TextEditingController(text: '${widget.disc.meta.year ?? g.year ?? ''}');
    _search();
  }

  @override
  void dispose() {
    _title.dispose();
    _year.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    if (_title.text.trim().isEmpty) return;
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final r = await widget.tmdb.search(_title.text.trim(), year: int.tryParse(_year.text.trim()), region: _region);
      if (mounted) setState(() => _results = r);
    } on TmdbException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return AlertDialog(
      title: const Text('Identify'),
      content: SizedBox(
        width: 560,
        height: 520,
        child: Column(children: [
          Row(children: [
            Expanded(
              child: TextField(
                controller: _title,
                decoration: const InputDecoration(labelText: 'Title', border: OutlineInputBorder()),
                onSubmitted: (_) => _search(),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 90,
              child: TextField(
                controller: _year,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
                decoration: const InputDecoration(labelText: 'Year', border: OutlineInputBorder()),
                onSubmitted: (_) => _search(),
              ),
            ),
            const SizedBox(width: 10),
            IconButton.filled(tooltip: 'Search', onPressed: _searching ? null : _search, icon: const Icon(Icons.search)),
          ]),
          const SizedBox(height: 12),
          DropdownButtonFormField<DiscRegion>(
            initialValue: _region,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Where the disc is from',
              helperText: 'Titles, descriptions, posters, release date and age rating for that edition',
              border: OutlineInputBorder(),
            ),
            items: [for (final r in discRegions) DropdownMenuItem(value: r, child: Text(r.label))],
            onChanged: (r) {
              if (r == null || r == _region) return;
              setState(() => _region = r);
              _search();
            },
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _searching
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!))
                    : (_results?.isEmpty ?? false)
                        ? const Center(child: Text('Nothing found. Try another title, or leave the year empty.'))
                        : ListView(children: [
                            for (final r in _results ?? const <TmdbResult>[])
                              ListTile(
                                contentPadding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                                leading: SizedBox(
                                  width: 46,
                                  height: 69,
                                  child: r.poster == null
                                      ? const Icon(Icons.movie_outlined)
                                      : ClipRRect(
                                          borderRadius: BorderRadius.circular(4),
                                          child: Image.network(tmdbImage(r.poster!, size: 'w92'),
                                              fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.movie_outlined)),
                                        ),
                                ),
                                title: Text(r.year == null ? r.title : '${r.title} (${r.year})'),
                                subtitle: Text(r.overview, maxLines: 2, overflow: TextOverflow.ellipsis,
                                    style: t.textTheme.bodySmall),
                                onTap: () => Navigator.pop(context, (r.id, _region)),
                              ),
                          ]),
          ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
    );
  }
}

/// Edit the stored metadata by hand.
class _EditDialog extends StatefulWidget {
  const _EditDialog({required this.api, required this.disc});
  final BeamDiscApi api;
  final Disc disc;

  @override
  State<_EditDialog> createState() => _EditDialogState();
}

class _EditDialogState extends State<_EditDialog> {
  static const _fields = [
    ('title', 'Title', 1),
    ('original_title', 'Original title', 1),
    ('year', 'Year', 1),
    ('runtime', 'Runtime (minutes)', 1),
    ('certification', 'Rating (PG-13, R…)', 1),
    ('genres', 'Genres', 1),
    ('tagline', 'Tagline', 1),
    ('overview', 'Overview', 6),
    ('director', 'Director', 1),
    ('cast', 'Cast', 2),
    ('studio', 'Studio', 1),
  ];
  late final Map<String, TextEditingController> _c;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final form = widget.disc.meta.toForm();
    _c = {for (final (k, _, _) in _fields) k: TextEditingController(text: form[k] ?? '')};
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    // Everything already stored (artwork, ids...) plus the edits.
    final form = widget.disc.meta.toForm()..remove('tried');
    for (final e in _c.entries) {
      form[e.key] = e.value.text.trim();
    }
    form['edited'] = '1';
    form['source'] = widget.disc.meta.source ?? 'user';
    try {
      await widget.api.saveMeta(widget.disc, form);
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit metadata'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final (k, label, lines) in _fields)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: TextField(
                  controller: _c[k],
                  minLines: lines,
                  maxLines: lines == 1 ? 1 : lines + 4,
                  keyboardType: k == 'year' || k == 'runtime' ? TextInputType.number : null,
                  inputFormatters: k == 'year' || k == 'runtime'
                      ? [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)]
                      : null,
                  decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
                ),
              ),
            if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _saving ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
