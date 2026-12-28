import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../metadata/matcher.dart';
import '../metadata/regions.dart';
import '../metadata/tmdb.dart';
import '../settings.dart';
import '../titles.dart';
import '../tracks.dart';
import '../posters.dart';
import '../widgets/poster_dialog.dart';
import '../widgets/disc_case.dart';
import '../widgets/tech_badges.dart';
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

/// BeamDisc plays decrypted backups. One still carrying CSS or AACS shows its
/// menus but can't play its titles, so say so before opening it.
Future<bool> _confirmEncrypted(BuildContext context, Disc d) async {
  final go = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      icon: const Icon(Icons.lock_outline),
      title: const Text('This disc is still encrypted'),
      content: Text('"${d.displayTitle}" was backed up without removing the '
          '${d.kind.isBluray ? 'Blu-ray copy protection (AACS)' : 'DVD copy protection (CSS)'}. '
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

/// A film or show: its information (poster, overview, credits), its discs
/// and the ways to play each, and what's on the chosen disc (format, size,
/// languages). A title on one disc has its play buttons under the heading;
/// one on several lists its discs, by season for a show.
class DiscPage extends StatefulWidget {
  const DiscPage({super.key, required this.api, required this.title, this.disc, this.ui = UiMode.desktop});
  final BeamDiscApi api;
  final TitleGroup title;

  /// The disc to show first (its id); else the one the user is part way
  /// through, else the first.
  final String? disc;

  /// Laid out for this interface: TV is larger and remote-driven, Mobile
  /// stacks everything in one column.
  final UiMode ui;

  @override
  State<DiscPage> createState() => _DiscPageState();
}

enum _Action { identify, edit, poster, refresh, clear }

class _DiscPageState extends State<DiscPage> {
  final _structures = <String, DiscStructure?>{};
  bool _busy = false;

  TitleGroup get g => widget.title;
  List<Disc> get _discs => g.discs;

  /// The disc whose details are shown (and, on one disc, played).
  late Disc _sel = _discs.where((x) => x.id == widget.disc).firstOrNull ?? g.resumeDisc ?? g.lead;

  /// The season shown, for a show with several.
  late int? _season = _sel.set?.season;

  /// The disc whose information heads the page: for a show, the shown
  /// season's first disc (each season has its own overview and poster).
  Disc get d => g.tv ? (_discs.where((x) => x.set?.season == _season).firstOrNull ?? g.lead) : g.lead;
  DiscMeta get m => d.meta;
  DiscStructure? get _structure => _structures[_sel.id];

  StreamSubscription<Disc>? _metaSub;

  @override
  void initState() {
    super.initState();
    // Film information found while the page is open (by the lookups the
    // shelf runs) shows here as it arrives.
    _metaSub = widget.api.metaChanges.listen((c) {
      final mine = _discs.where((x) => x.id == c.id).firstOrNull;
      if (mine == null) return;
      if (!identical(c, mine)) mine.meta = c.meta;
      _refresh();
    });
    AutoMatcher.queued.addListener(_refresh);
    for (final x in _discs) {
      widget.api.meta(x).then((_) => _refresh(), onError: (_) {});
    }
    _loadStructure(_sel);
    // The others' too (small, cached by the server): their rows show the
    // main feature's length.
    for (final x in _discs.take(40)) {
      _loadStructure(x);
    }
  }

  void _loadStructure(Disc x) {
    if (_structures.containsKey(x.id)) return;
    _structures[x.id] = null;
    widget.api.structure(x).then((s) {
      if (mounted) setState(() => _structures[x.id] = s);
    }, onError: (_) {});
  }

  void _select(Disc x) => setState(() {
        _sel = x;
        _loadStructure(x);
      });

  @override
  void dispose() {
    _metaSub?.cancel();
    AutoMatcher.queued.removeListener(_refresh);
    super.dispose();
  }

  /// Film information for this disc is being looked up right now.
  bool get _lookingUp => !m.known && AutoMatcher.queued.value.contains(d.id);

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

  /// Save [hit]'s details for this disc and every other disc of its set
  /// (each disc of a series gets its own season's).
  Future<void> _saveForSet(Tmdb tmdb, TmdbResult hit, DiscRegion region) async {
    final discs = d.set == null ? [d] : await widget.api.setOf(d);
    final bySeason = <int?, Map<String, String>>{};
    for (final x in discs) {
      final season = hit.tv ? x.set?.season : null;
      final fields = bySeason[season] ??= await detailsFor(tmdb, hit, x, region: region);
      final saved = await widget.api.saveMeta(x, fields);
      if (x.id == d.id) d.meta = saved;
    }
  }

  /// Mark the whole title (every disc) as watched, or not.
  Future<void> _toggleWatched() => _guarded(() async {
        final to = !g.watched;
        for (final x in _discs) {
          if (x.meta.watched != to) await widget.api.setWatched(x, to);
        }
        _refresh();
      });

  Future<void> _toggleDiscWatched(Disc x) => _guarded(() async {
        await widget.api.setWatched(x, !x.meta.watched);
        _refresh();
      });

  /// The other discs that share [d]'s details and poster: a film's are every
  /// disc's; a show's, the season's discs'.
  List<Disc> _alsoFor() => [
        for (final x in _discs)
          if (x.id != d.id && (!g.tv || x.set?.season == d.set?.season)) x
      ];

  Future<void> _action(_Action a) async {
    switch (a) {
      case _Action.identify:
        final tmdb = await tmdbClient();
        if (tmdb == null) return _toast('Add a TMDB API key in Settings to look films up.');
        if (!mounted) return;
        final pick = await showDialog<(TmdbResult, DiscRegion)>(
            context: context, builder: (_) => _IdentifyDialog(tmdb: tmdb, disc: d));
        if (pick != null) {
          await _guarded(() async {
            await _saveForSet(tmdb, pick.$1, pick.$2);
            _refresh();
          });
        }
        tmdb.close();
      case _Action.edit:
        final also = _alsoFor();
        final saved = await showDialog<bool>(
            context: context, builder: (_) => _EditDialog(api: widget.api, disc: d, also: also));
        if (saved == true) _refresh();
      case _Action.poster:
        final changed = await showDialog<bool>(
            context: context,
            builder: (_) =>
                PosterDialog(api: widget.api, discs: [d, ..._alsoFor()], canPickFile: widget.ui != UiMode.tv));
        if (changed == true) _refresh();
      case _Action.refresh:
        final tmdb = await tmdbClient();
        final id = m.tmdb;
        if (tmdb == null || id == null) return;
        // The same edition as before (North America if none was chosen).
        await _guarded(() async {
          await _saveForSet(tmdb, TmdbResult(id: id, title: m.title ?? '', tv: m.isTv), regionFor(m.region));
          _refresh();
          _toast('Updated from TMDB.');
        });
        tmdb.close();
      case _Action.clear:
        await _guarded(() async {
          // Marked as edited so automatic matching doesn't fill it straight back in.
          for (final x in _discs) {
            await widget.api.saveMeta(x, {'edited': '1'});
          }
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
                  if (g.multi) ...[
                    const SizedBox(height: 32),
                    _discList(t, wide, tv),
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
            color: d.kind.isBluray ? const Color(0xFF0B3D91) : const Color(0xFF16181D),
            borderRadius: BorderRadius.circular(8),
            boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 24, offset: Offset(0, 8))],
          ),
          clipBehavior: Clip.antiAlias,
          child: !m.hasPoster
              ? _blankCover()
              : Image(
                  image: posterImage(m, size: 'w500')!,
                  fit: BoxFit.cover,
                  frameBuilder: _fadeIn,
                  errorBuilder: (_, __, ___) => _blankCover()),
        ),
      );

  /// The cover until there's a poster: the case's format banner, the disc,
  /// and the title.
  Widget _blankCover() {
    final blu = d.kind.isBluray;
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          height: w * 0.13,
          color: blu ? const Color(0xFF1E6AE0) : const Color(0xFF2D3038),
          alignment: Alignment.center,
          child: Text(blu ? 'Blu-ray' : 'DVD',
              style: TextStyle(fontSize: w * 0.07, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: 1)),
        ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.all(w * 0.08),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(Icons.album, size: w * 0.32, color: Colors.white.withValues(alpha: 0.22)),
              SizedBox(height: w * 0.06),
              Text(d.displayTitle,
                  textAlign: TextAlign.center,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: w * 0.075, fontWeight: FontWeight.w600, color: Colors.white70)),
            ]),
          ),
        ),
      ]);
    });
  }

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
        for (final (kind, encrypted) in g.formats) FormatTag(kind, encrypted: encrypted, size: 13),
        if (g.multi) _setBadge(),
        for (final f in facts) Text(f, style: t.textTheme.titleMedium?.copyWith(color: Colors.white70)),
        if (m.rating != null)
          Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.star_rounded, size: 20, color: Color(0xFFF5C518)),
            const SizedBox(width: 4),
            Text(m.rating!, style: t.textTheme.titleMedium?.copyWith(color: Colors.white70)),
          ]),
        if (g.watched)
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
      if (_structure case final s?) ...[
        const SizedBox(height: 16),
        TechBadges(badgesFor(s, _mainOf(s))),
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
      if (_lookingUp) ...[
        const SizedBox(height: 16),
        Row(children: [
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 10),
          Text('Looking up film information…', style: t.textTheme.bodyMedium?.copyWith(color: Colors.white70)),
        ]),
      ] else if (!m.known) ...[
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
              TextSpan(text: '$label  ', style: const TextStyle(color: Colors.white38, fontWeight: FontWeight.w600)),
              TextSpan(text: value, style: const TextStyle(color: Colors.white70)),
            ])),
          ),
    ]);
  }

  /// Where Fast Play picks up on [x]: where the user stopped, unless
  /// they've since watched it to the end.
  static ResumePoint? _resumeOf(Disc x) => x.meta.watched ? null : x.meta.resume;

  static String _clock(Duration d) {
    final h = d.inHours, mm = d.inMinutes % 60, ss = d.inSeconds % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(mm)}:${two(ss)}' : '$mm:${two(ss)}';
  }

  /// Authentic Play, Fast Play (or Resume) and Start over, for disc [x].
  List<Widget> _playButtons(Disc x, {bool autofocus = false, bool compact = false}) {
    final resume = _resumeOf(x);
    final pad = compact
        ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
        : const EdgeInsets.symmetric(horizontal: 22, vertical: 18);
    return [
      FilledButton.icon(
        autofocus: autofocus,
        style: FilledButton.styleFrom(padding: pad),
        icon: const Icon(Icons.album),
        label: const Text('Authentic Play'),
        onPressed: () => playDisc(context, widget.api, x).then((_) => _refresh()),
      ),
      FilledButton.tonalIcon(
        style: FilledButton.styleFrom(padding: pad),
        icon: const Icon(Icons.play_arrow),
        label: Text(resume == null ? 'Fast Play' : 'Resume ${_clock(resume.position)}'),
        onPressed: () => playDisc(context, widget.api, x, fast: true, resume: resume).then((_) => _refresh()),
      ),
      if (resume != null)
        TextButton.icon(
          icon: const Icon(Icons.replay),
          label: const Text('Start over'),
          onPressed: () => playDisc(context, widget.api, x, fast: true).then((_) => _refresh()),
        ),
    ];
  }

  Widget _buttons(ThemeData t) {
    return Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
      // On one disc, play it from here; on several, from the list of discs.
      if (!g.multi) ..._playButtons(_sel, autofocus: true),
      IconButton.outlined(
        tooltip: g.watched ? 'Mark as unwatched' : g.multi ? 'Mark every disc as watched' : 'Mark as watched',
        isSelected: g.watched,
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
          const PopupMenuItem(value: _Action.poster, child: ListTile(
              leading: Icon(Icons.image_outlined), title: Text('Change poster…'),
              subtitle: Text('Use your own picture'))),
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

  /// "3 SEASONS · 12 DISCS" or "2 DISCS".
  Widget _setBadge() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: Colors.white24),
        ),
        child: Text(
            [
              if (g.tv && g.seasons.where((s) => s != null && s > 0).length > 1)
                '${g.seasons.where((s) => s != null && s > 0).length} SEASONS',
              '${_discs.length} DISCS',
            ].join(' · '),
            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.5)),
      );

  /// The main feature of [s]: the film, or the longest episode. Null when
  /// the disc has none (a disc of extras).
  static DiscTitle? _mainOf(DiscStructure? s) {
    final m = s?.mainTitle;
    return m?.cls == TitleClass.main ? m : null;
  }

  /// The title's discs, each with its own play buttons; a show's in a tab
  /// per season. The chosen disc's details are shown below the list.
  Widget _discList(ThemeData t, bool wide, bool tv) {
    final seasons = g.tv ? g.seasons : const <int?>[null];
    final shown = g.tv && seasons.length > 1 ? _discs.where((x) => x.set?.season == _season).toList() : _discs;
    final first = (g.resumeDisc != null && shown.contains(g.resumeDisc)) ? g.resumeDisc! : shown.firstOrNull;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(g.tv ? 'Seasons and discs' : 'Discs',
          style: t.textTheme.titleLarge?.copyWith(color: Colors.white, fontWeight: FontWeight.w600)),
      if (g.tv && seasons.length > 1) ...[
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final s in seasons)
            ChoiceChip(
              label: Text(_seasonTitle(s)),
              selected: s == _season,
              onSelected: (_) => setState(() {
                _season = s;
                final firstOfSeason = _discs.where((x) => x.set?.season == s).firstOrNull;
                if (firstOfSeason != null) _select(firstOfSeason);
              }),
            ),
        ]),
      ],
      const SizedBox(height: 12),
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 980),
        child: Column(children: [
          for (final x in shown) _discRow(t, x, wide: wide, autofocus: identical(x, first)),
        ]),
      ),
    ]);
  }

  /// "Season 2", or TMDB's name for it ("Book Two: Earth").
  String _seasonTitle(int? s) {
    final named = _discs.where((x) => x.set?.season == s && x.meta.seasonName != null).firstOrNull;
    return named?.meta.seasonName ?? seasonName(s);
  }

  /// What a disc is called in the list.
  static String _discName(Disc x, int i) => x.discLabel ?? x.seasonLabel ?? 'Disc ${i + 1}';

  Widget _discRow(ThemeData t, Disc x, {required bool wide, bool autofocus = false}) {
    final i = _discs.indexOf(x);
    final main = _mainOf(_structures[x.id]);
    final selected = identical(x, _sel);
    final facts = [
      if (main != null) _runtime((main.seconds / 60).round()),
      x.isFolder ? 'Disc folder' : 'ISO image',
      if (x.size != null) '${(x.size! / 1e9).toStringAsFixed(1)} GB',
    ].join(' · ');
    final label = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(
          child: Text(_discName(x, i),
              overflow: TextOverflow.ellipsis,
              style: t.textTheme.titleMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w600)),
        ),
        const SizedBox(width: 10),
        FormatTag(x.kind, encrypted: x.encrypted, size: 12),
      ]),
      const SizedBox(height: 4),
      Text(facts, style: t.textTheme.bodySmall?.copyWith(color: Colors.white54)),
    ]);
    final actions = Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      ..._playButtons(x, autofocus: autofocus, compact: true),
      IconButton(
        tooltip: x.meta.watched ? 'Mark this disc as unwatched' : 'Mark this disc as watched',
        isSelected: x.meta.watched,
        icon: const Icon(Icons.check_circle_outline),
        selectedIcon: const Icon(Icons.check_circle, color: watchedGreen),
        onPressed: _busy ? null : () => _toggleDiscWatched(x),
      ),
      IconButton(
        tooltip: 'About this disc',
        isSelected: selected,
        icon: const Icon(Icons.info_outline),
        selectedIcon: const Icon(Icons.info),
        onPressed: () => _select(x),
      ),
    ]);
    final r = _resumeOf(x);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: selected ? 0.09 : 0.05),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: selected ? Colors.white24 : Colors.transparent),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
          child: wide
              ? Row(children: [Expanded(child: label), const SizedBox(width: 12), actions])
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [label, const SizedBox(height: 10), actions]),
        ),
        if (r != null)
          LinearProgressIndicator(
              value: r.fraction, minHeight: 3, color: const Color(0xFFE53935), backgroundColor: Colors.black26),
      ]),
    );
  }

  /// The chosen disc itself: what the server read from its files and tables.
  Widget _discInfo(ThemeData t, bool wide) {
    final d = _sel;
    final s = _structure;
    final main = _mainOf(s);
    final extras = s?.titles.where((x) => x.cls == TitleClass.extra).length ?? 0;
    final games = s?.titles.where((x) => x.cls == TitleClass.interactive).length ?? 0;
    final counts = [if (extras > 0) '$extras extras', if (games > 0) '$games interactive'].join(', ');
    String langs(List<DiscTrack> tr) {
      final names = <String>{};
      for (final x in tr) {
        final note = noteLabel(x.note)?.toLowerCase();
        names.add([
          if (x.lang.isNotEmpty) languageName(x.lang) else if (x.sound.isEmpty) 'No language given',
          if (x.sound.isNotEmpty) x.sound,
          if (note != null) '($note)',
        ].join(' '));
      }
      return names.isEmpty ? 'None' : names.join(', ');
    }

    final picture = [if (main != null && main.standard.isNotEmpty) main.standard, if (main?.aspect != null) main!.aspect!].join(', ');

    final told = main != null && s!.report.isNotEmpty;
    final rows = <(String, String)>[
      ('Format', switch (d.kind) {
        DiscKind.bluray => 'Blu-ray',
        DiscKind.uhd => '4K Ultra HD Blu-ray',
        DiscKind.dvdVideo => 'DVD-Video',
        DiscKind.dvdAudio => 'DVD-Audio',
        DiscKind.unknown => 'Unknown',
      }),
      ('Stored as', d.isFolder ? 'Disc folder' : 'ISO image'),
      if ((d.size ?? s?.bytes ?? 0) case final n when n > 0) ('Size', '${(n / 1e9).toStringAsFixed(2)} GB'),
      if (s != null && s.disc.isNotEmpty) ('Disc type', s.disc),
      ('Location', d.path),
      if (main != null) ('Main feature', '${_runtime((main.seconds / 60).round())}'
          '${s!.isBluray ? ' · playlist ${main.n.toString().padLeft(5, '0')}' : ' · title ${main.n}'}'),
      if (s != null) ('Titles', '${s.titles.length}${counts.isEmpty ? '' : ' ($counts)'}'),
      // The report below says all this, and more.
      if (picture.isNotEmpty && !told) ('Picture', picture),
      if (main != null && !told) ('Audio', langs(main.audio)),
      if (main != null && !told) ('Subtitles', langs(main.subs)),
      if (main != null && main.captions) ('Closed captions', 'Yes'),
      if (s != null && s.regions.isNotEmpty) ('Region', s.regions.join(', ')),
      ('Added', _date(d.added)),
      if (s != null && !s.hasMenu) ('Menu', 'None: the disc only plays'),
      if (d.encrypted)
        ('Protection', 'Still encrypted (${d.kind.isBluray ? 'AACS' : 'CSS'}): '
            'back it up again without the protection'),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(g.multi ? 'About ${[if (d.seasonLabel != null && d.discLabel != null) d.seasonLabel!, _discName(d, _discs.indexOf(d))].join(' · ')}' : 'Disc',
          style: t.textTheme.titleLarge?.copyWith(color: Colors.white, fontWeight: FontWeight.w600)),
      const SizedBox(height: 12),
      Container(
        constraints: const BoxConstraints(maxWidth: 820),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(10)),
        child: Column(children: [
          for (final (k, v) in rows) _infoRow(k, v, wide ? 150 : 110),
          if (s == null)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('Reading the disc…', style: TextStyle(color: Colors.white38)),
            ),
        ]),
      ),
      if (told) ...[
        const SizedBox(height: 24),
        Text('Technical information', style: t.textTheme.titleLarge?.copyWith(color: Colors.white, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text('The main feature, read from the video and sound themselves.', style: t.textTheme.bodySmall?.copyWith(color: Colors.white54)),
        const SizedBox(height: 12),
        for (final (name, lines) in _reportParts(s.report)) _reportPart(d.id, name, lines, wide),
      ],
    ]);
  }

  static Widget _infoRow(String k, String v, double w) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: w, child: Text(k, style: const TextStyle(color: Colors.white54))),
          const SizedBox(width: 8),
          Expanded(child: SelectableText(v, style: const TextStyle(color: Colors.white))),
        ]),
      );

  /// The report's parts with languages by name, and the subtitles, which
  /// have a line or two each, together in one.
  static List<(String, List<(String, String)>)> _reportParts(List<(String, List<(String, String)>)> report) {
    final out = <(String, List<(String, String)>)>[];
    final text = <(String, String)>[];
    for (final (name, lines) in report) {
      final said = [
        for (final (k, v) in lines) (k, k == 'Language' ? languageName(v) : k == 'Purpose' ? noteLabel(v) ?? v : v),
      ];
      if (name.startsWith('Text')) {
        final of = Map.fromEntries([for (final (k, v) in said) MapEntry(k, v)]);
        text.add((name == 'Text' ? 'Text #1' : name, [of['Language'] ?? 'No language given', of['Purpose'], of['Format']].nonNulls.join(' · ')));
      } else {
        out.add((name, said));
      }
    }
    if (text.isNotEmpty) out.add(('Subtitles', text));
    return out;
  }

  Widget _reportPart(String disc, String name, List<(String, String)> lines, bool wide) {
    String? of(String k) => lines.where((l) => l.$1 == k).firstOrNull?.$2;
    final summary = switch (name) {
      'General' => [of('Duration'), of('Overall bit rate')],
      'Subtitles' => ['${lines.length} track${lines.length == 1 ? '' : 's'}'],
      'Video' => [of('Format'), of('Format profile'), of('Bit rate')],
      _ => [of('Language'), of('Commercial name') ?? of('Format'), of('Channel(s)'), of('Bit rate'), of('Purpose')],
    }.nonNulls.join(' · ');
    return Container(
      constraints: const BoxConstraints(maxWidth: 820),
      margin: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: ValueKey('report $disc $name'),
          initiallyExpanded: name == 'General' || name == 'Video',
          shape: const Border(),
          collapsedShape: const Border(),
          iconColor: Colors.white70,
          collapsedIconColor: Colors.white54,
          title: Text(name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
          subtitle: Text(summary, style: const TextStyle(color: Colors.white54)),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          children: [for (final (k, v) in lines) _infoRow(k, v, wide ? 240 : 130)],
        ),
      ),
    );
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
  // A series' disc (a Season folder, or looked up as one before) searches
  // TV series; anything else films.
  late bool _tv = widget.disc.set?.tv ?? widget.disc.meta.isTv;

  @override
  void initState() {
    super.initState();
    final g = guessFor(widget.disc);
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
      final title = _title.text.trim(), year = int.tryParse(_year.text.trim());
      final r = _tv
          ? await widget.tmdb.searchTv(title, year: year, region: _region)
          : await widget.tmdb.search(title, year: year, region: _region);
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
          Row(children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, icon: Icon(Icons.movie_outlined), label: Text('Film')),
                ButtonSegment(value: true, icon: Icon(Icons.tv), label: Text('TV series')),
              ],
              selected: {_tv},
              onSelectionChanged: (v) {
                setState(() => _tv = v.first);
                _search();
              },
            ),
            const SizedBox(width: 12),
            if (widget.disc.set != null)
              Expanded(
                child: Text('Saved for every disc of this ${widget.disc.set!.tv ? 'show' : 'film'}.',
                    style: t.textTheme.bodySmall),
              ),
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
                                      ? Icon(r.tv ? Icons.tv : Icons.movie_outlined)
                                      : ClipRRect(
                                          borderRadius: BorderRadius.circular(4),
                                          child: Image.network(tmdbImage(r.poster!, size: 'w92'),
                                              fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.movie_outlined)),
                                        ),
                                ),
                                title: Text(r.year == null ? r.title : '${r.title} (${r.year})'),
                                subtitle: Text(r.overview, maxLines: 2, overflow: TextOverflow.ellipsis,
                                    style: t.textTheme.bodySmall),
                                onTap: () => Navigator.pop(context, (r, _region)),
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
  const _EditDialog({required this.api, required this.disc, this.also = const []});
  final BeamDiscApi api;
  final Disc disc;

  /// The other discs the same details are saved for.
  final List<Disc> also;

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
      for (final x in widget.also) {
        // Each keeps its own artwork and ids; the edited fields are shared.
        final f = x.meta.toForm()..remove('tried');
        for (final e in _c.entries) {
          f[e.key] = e.value.text.trim();
        }
        f['edited'] = '1';
        f['source'] = x.meta.source ?? 'user';
        await widget.api.saveMeta(x, f);
      }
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
