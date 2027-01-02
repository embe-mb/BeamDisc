import 'dart:async';

import 'package:flutter/material.dart';

import '../input/arrow_focus.dart';
import '../activity.dart';
import '../api.dart';
import '../dev_env.dart';
import '../metadata/matcher.dart';
import '../settings.dart';
import '../shelf_view.dart';
import '../system_insets.dart';
import '../titles.dart';
import '../widgets/disc_case.dart';
import 'accounts.dart';
import 'connect.dart';
import 'dashboard.dart';
import 'disc_page.dart';
import 'libraries.dart';
import 'settings_screen.dart';
import '../widgets/logo.dart';
import '../window.dart';
import 'sign_in.dart';

/// The shelf: every film and show on the server, one case each however many
/// discs it has. Pick one to open its page, which lists its discs. Libraries are picked from the side (Desktop) or a row of tabs (TV,
/// Mobile); the shelf refreshes by itself as the server finds discs and film
/// information arrives.
class ShelfScreen extends StatefulWidget {
  const ShelfScreen({super.key, required this.api});
  final BeamDiscApi api;

  @override
  State<ShelfScreen> createState() => _ShelfScreenState();
}

class _ShelfScreenState extends State<ShelfScreen> {
  List<Library> _libraries = [];
  List<Disc> _discs = [];
  List<TitleGroup> _titles = [];
  int? _library; // null = all libraries (on TV: the home rows)
  ShelfView _view = const ShelfView();
  String _query = '';
  String? _error;
  bool _loading = true;
  bool _autoplayed = false;
  // The interface the shelf is drawn for (the same setting as the player's).
  UiMode _ui = UiMode.desktop;
  bool _captions = false; // titles under the posters (Settings › Interface)
  bool _searching = false;
  final _searchText = TextEditingController();
  final _searchFocus = FocusNode();
  late final ServerActivity _activity = ServerActivity(widget.api)..onDiscsChanged = _load;
  StreamSubscription<Disc>? _metaSub;
  late final AutoMatcher _matcher = AutoMatcher(widget.api, onChanged: (_) {});

  @override
  void initState() {
    super.initState();
    _loadUi();
    ShelfView.load().then((v) {
      if (mounted) setState(() => _view = v);
    });
    _metaSub = widget.api.metaChanges.listen(_metaChanged);
    _load();
    _activity.start();
  }

  Future<void> _loadUi() async {
    final ui = await InterfacePrefs.effective();
    final captions = await InterfacePrefs.titlesUnderPosters();
    if (mounted && (ui != _ui || captions != _captions)) {
      setState(() {
        _ui = ui;
        _captions = captions;
      });
    }
  }

  @override
  void dispose() {
    _matcher.stop();
    _activity.dispose();
    _metaSub?.cancel();
    _searchText.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  /// Opens the search, ready to type. (Autofocus alone does nothing when
  /// something else has the focus, as a poster or the button does.)
  void _openSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searching) _searchFocus.requestFocus();
    });
  }

  /// A disc's information changed somewhere in the app (a lookup, an edit,
  /// a watched tick): show it on the shelf's copy of the disc too.
  void _metaChanged(Disc changed) {
    if (!mounted) return;
    for (final d in _discs) {
      if (d.id == changed.id) {
        if (!identical(d, changed)) d.meta = changed.meta;
        setState(() {});
        return;
      }
    }
  }

  bool get _scanning => _activity.now.scanning || _activity.now.probing > 0;

  Future<void> _load() async {
    setState(() => _loading = _discs.isEmpty);
    try {
      if (widget.api.account == null) await widget.api.me();
      final libs = await widget.api.libraries();
      final discs = await widget.api.discs();
      if (!mounted) return;
      setState(() {
        _libraries = libs;
        _discs = discs;
        _titles = groupTitles(discs);
        _error = null;
        if (_library != null && !libs.any((l) => l.id == _library)) _library = null;
      });
      _autoplay();
      // Film information is the admins' to fill in.
      if (widget.api.isAdmin) _matcher.run(discs);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.unauthorized) return _switchUser(); // the session has ended
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // Ask the server to look for new discs; the shelf refreshes as it finds them.
  Future<void> _rescan() async {
    try {
      await widget.api.rescan();
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      return;
    }
    _activity.poke();
  }

  Future<void> _manageLibraries() async {
    await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => LibrariesScreen(api: widget.api)));
    if (!mounted) return;
    await _load();
    _activity.poke();
  }

  /// Sign out and go back to the profiles.
  Future<void> _switchUser() async {
    _matcher.stop();
    _activity.stop();
    final saved = await SavedServer.load();
    await widget.api.logout();
    final address = saved?.address ?? widget.api.base.toString();
    await SavedServer(address, null).save();
    if (!mounted) return;
    // Checks the server again: it may now need setting up.
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => ReconnectScreen(address: address)));
  }

  Future<void> _account(String action) async {
    switch (action) {
      case 'dashboard':
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => DashboardScreen(api: widget.api, onShelfChanged: () => _activity.poke())));
      case 'password':
        await showChangePassword(context, widget.api);
      case 'switch':
        await _switchUser();
      case 'server':
        await _changeServer();
      case 'exit':
        await exitBeamDisc();
    }
  }

  Widget _accountButton() {
    final a = widget.api.account;
    return PopupMenuButton<String>(
      tooltip: a == null ? 'Account' : 'Signed in as ${a.name}',
      onSelected: _account,
      itemBuilder: (_) => [
        PopupMenuItem(
          enabled: false,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: ProfileAvatar(name: a?.name ?? '?', size: 36),
            // Shown as a heading, not greyed out like a disabled item.
            title: Text(a?.name ?? '', style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
            subtitle: Text(a?.admin == true ? 'Admin' : 'User',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
        ),
        const PopupMenuDivider(),
        if (a?.admin == true)
          const PopupMenuItem(value: 'dashboard', child: ListTile(
              leading: Icon(Icons.space_dashboard_outlined), title: Text('Dashboard'))),
        const PopupMenuItem(value: 'password', child: ListTile(
            leading: Icon(Icons.key_outlined), title: Text('Change password'))),
        const PopupMenuItem(value: 'switch', child: ListTile(
            leading: Icon(Icons.switch_account_outlined), title: Text('Switch user'))),
        const PopupMenuItem(value: 'server', child: ListTile(
            leading: Icon(Icons.dns_outlined), title: Text('Change server'))),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'exit', child: ListTile(
            leading: Icon(Icons.power_settings_new), title: Text('Exit BeamDisc'))),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: ProfileAvatar(name: a?.name ?? '?', size: 32),
      ),
    );
  }

  Future<void> _changeServer() async {
    _matcher.stop();
    _activity.stop();
    await widget.api.logout();
    final saved = await SavedServer.load();
    await SavedServer.forget();
    widget.api.close();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => ConnectScreen(initial: saved)));
  }

  Future<void> _open(TitleGroup g, {String? disc}) async {
    // A disc of a show is on its season's page.
    final at = g.bySeason ? g.discs.where((d) => d.id == disc).firstOrNull : null;
    final season = at != null;
    if (at != null) g = g.season(at.set?.season);
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => DiscPage(api: widget.api, title: g, disc: disc, ui: _ui, season: season)));
    if (mounted) setState(() {}); // watched state or metadata may have changed
  }

  Future<void> _play(Disc d, {bool fast = false, DvdStart? start, ResumePoint? resume}) async {
    await playDisc(context, widget.api, d, fast: fast, start: start, resume: resume);
    if (mounted) setState(() {});
  }

  // Developer aid for testing the real app: BEAMDISC_AUTOPLAY=<disc id or
  // path> opens that disc once the shelf has loaded; BEAMDISC_DVD_START=menu
  // or wholeDisc picks the DVD start for it, BEAMDISC_FAST=1 uses Fast Play
  // and =resume Resume,
  // BEAMDISC_OPEN=1 opens the disc's page instead of playing.
  // BEAMDISC_DASHBOARD=1 (or log, server) opens the Dashboard (on that tab).
  void _autoplay() {
    final dash = devEnv['BEAMDISC_DASHBOARD'];
    if (!_autoplayed && dash != null && dash.isNotEmpty && widget.api.isAdmin) {
      _autoplayed = true;
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => DashboardScreen(
          api: widget.api, initialTab: const {'log': 1, 'server': 2}[dash] ?? 0)));
      return;
    }
    final want = devEnv['BEAMDISC_AUTOPLAY'];
    if (_autoplayed || want == null || want.isEmpty) return;
    _autoplayed = true;
    final d = _discs.where((d) => d.id == want || d.path == want).firstOrNull;
    if (d == null) return;
    if (devEnv['BEAMDISC_OPEN'] == '1') {
      final g = _titles.where((g) => g.contains(d.id)).firstOrNull;
      if (g != null) _open(g, disc: d.id);
      return;
    }
    final s = devEnv['BEAMDISC_DVD_START'];
    _play(d,
        fast: devEnv['BEAMDISC_FAST'] == '1',
        resume: devEnv['BEAMDISC_FAST'] == 'resume' ? d.meta.resume : null,
        start: s == 'menu' ? DvdStart.menu : s == 'wholeDisc' ? DvdStart.wholeDisc : null);
  }

  Future<void> _discOptions(TitleGroup g, Offset at) async {
    final d = g.resumeDisc ?? g.lead;
    // A title on several discs: pick the disc on its page.
    final one = !g.multi;
    // Many Video CDs have no menus: they only play.
    final bare = d.kind == DiscKind.vcd &&
        !((await widget.api.structure(d).timeout(const Duration(seconds: 2), onTimeout: () => null))?.numberMenus ?? false);
    if (!mounted) return;
    final pick = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        if (one && !bare)
        const PopupMenuItem(value: 'authentic', child: ListTile(
            leading: Icon(Icons.album), title: Text('Authentic Play'),
            subtitle: Text('As a disc player would play it'))),
        if (!d.meta.watched && d.meta.resume != null)
          PopupMenuItem(value: 'resume', child: ListTile(
              leading: const Icon(Icons.play_arrow), title: const Text('Resume'),
              subtitle: Text(one ? 'Where you stopped' : 'Where you stopped: ${_where(d)}'))),
        if (one)
          PopupMenuItem(value: 'fast', child: bare
              ? const ListTile(leading: Icon(Icons.play_arrow), title: Text('Play'), subtitle: Text('From the start'))
              : const ListTile(
                  leading: Icon(Icons.fast_forward), title: Text('Fast Play'), subtitle: Text('Straight to the film'))),
        PopupMenuItem(value: 'open', child: ListTile(
            leading: const Icon(Icons.info_outline), title: Text(one ? 'Details' : g.bySeason ? 'Seasons and details' : 'Discs and details'))),
      ],
    );
    switch (pick) {
      case 'authentic':
        _play(d);
      case 'resume':
        _play(d, resume: d.meta.resume);
      case 'fast':
        _play(d, fast: true);
      case 'open':
        _open(g);
    }
  }

  /// "Season 2 · Disc 1", for a disc of a title on several.
  static String _where(Disc d) =>
      [if (d.seasonLabel != null) d.seasonLabel!, d.discLabel ?? 'the disc'].join(' · ');

  Future<void> _settings() async {
    final librariesChanged = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => SettingsScreen(api: widget.api, ui: _ui)));
    if (!mounted) return;
    await _loadUi(); // the interface may have changed
    if (librariesChanged == true) {
      await _load();
      _activity.poke();
    } else if (widget.api.isAdmin) {
      _matcher.run(_discs);
    }
  }

  void _sortFilter() => showSortFilter(
        context,
        view: _view,
        tv: _ui == UiMode.tv,
        sheet: _ui == UiMode.mobile,
        onChanged: (v) => setState(() => _view = v),
      );

  /// The titles in [library] (null: every library), filtered, searched and
  /// sorted as chosen.
  List<TitleGroup> _shown(int? library) =>
      _view.apply(_titles.where((g) => library == null || g.library == library), _query);

  int _count(int? library) => library == null ? _titles.length : _titles.where((g) => g.library == library).length;

  String get _placeName =>
      _library == null ? 'Everything' : (_libraries.where((l) => l.id == _library).firstOrNull?.name ?? 'Library');

  @override
  Widget build(BuildContext context) => switch (_ui) {
        UiMode.tv => _buildTv(),
        UiMode.mobile => _buildMobile(),
        _ => _buildDesktop(),
      };

  /// What fills the shelf: the titles as a grid, or a message when there's
  /// nothing to show.
  Widget _content(List<TitleGroup> discs, {required double extent, required double spacing, EdgeInsets? padding}) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return _message(Icons.cloud_off, _error!, action: ('Try again', _load));
    if (_libraries.isEmpty) {
      return widget.api.isAdmin
          ? _message(Icons.video_library_outlined,
              'No libraries yet. Add a folder of disc images or disc folders on the server to start.',
              action: ('Add a library', _manageLibraries))
          : _message(Icons.video_library_outlined, 'No libraries yet. Ask an admin to add one.');
    }
    if (discs.isEmpty) {
      final narrowed = _query.trim().isNotEmpty || _view.filters > 0;
      return _message(
          narrowed ? Icons.filter_alt_off_outlined : Icons.album_outlined,
          _query.trim().isNotEmpty
              ? 'Nothing matches "${_query.trim()}".'
              : _view.filters > 0
                  ? 'Nothing matches the filters.'
                  : _scanning
                      ? 'Looking for discs…'
                      : 'No discs yet. Give each film a folder of its own inside the library folder, with its '
                          'discs in it (Disc 1.iso, Disc 2.iso, or folders with VIDEO_TS / BDMV); for a TV show, '
                          'a folder per season inside the show\'s folder.',
          action: narrowed
              ? ('Clear search and filters', () {
                  _searchText.clear();
                  setState(() {
                    _query = '';
                    _view = _view.copyWith(
                        watch: WatchFilter.all, format: FormatFilter.all, type: TypeFilter.all, missingInfo: false);
                  });
                  _view.save();
                })
              : null);
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(builder: (context, c) {
        final pad = clearOfSystemBars(context, padding ?? EdgeInsets.all(spacing));
        final room = c.maxWidth - pad.horizontal;
        final columns = (room / (extent + spacing)).ceil().clamp(1, 100);
        final width = (room - spacing * (columns - 1)) / columns;
        return GridView.builder(
          padding: pad,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: _caseHeight(context, width),
            mainAxisSpacing: spacing,
            crossAxisSpacing: spacing,
          ),
          itemCount: discs.length,
          itemBuilder: (_, i) => _case(discs[i], autofocus: i == 0),
        );
      }),
    );
  }

  /// Read from across the room on a TV.
  double get _captionSize => _ui == UiMode.tv ? 16 : 13;

  /// How tall a case [width] wide is: a 2:3 poster with the title under it,
  /// or with the format banner across its top.
  double _caseHeight(BuildContext context, double width) =>
      _captions ? width * 1.5 + DiscCase.captionHeight(context, size: _captionSize) : width / 0.66;

  Widget _case(TitleGroup d, {bool autofocus = false, double focusScale = 1.04}) => DiscCase(
        key: ValueKey(d.key),
        title: d,
        caption: _captions,
        captionSize: _captionSize,
        focusScale: focusScale,
        // Only while the shelf is on top: a covered shelf that rebuilds
        // mustn't take the player's keys.
        autofocus: autofocus && (ModalRoute.of(context)?.isCurrent ?? true),
        onPlay: () => _open(d),
        onOptions: (at) => _discOptions(d, at),
      );

  /// The sort and filter button, with a count of the filters in use.
  Widget _sortFilterButton({double size = 24, bool tv = false}) {
    final n = _view.filters;
    final icon = Icon(Icons.tune, size: size);
    if (tv) {
      return _TvButton(icon: Icons.tune, label: 'Sort and filter', badge: n, onPressed: _sortFilter);
    }
    return IconButton(
      tooltip: 'Sort and filter',
      iconSize: size,
      onPressed: _sortFilter,
      icon: n == 0 ? icon : Badge(label: Text('$n'), child: icon),
    );
  }

  /// A line under the search saying how the shelf is narrowed and sorted.
  Widget _viewSummary(ThemeData t, int shown) {
    final parts = <String>[
      '$shown ${shown == 1 ? 'title' : 'titles'}',
      'by ${_view.sortBy.label.toLowerCase()}${_view.descending == ShelfView.defaultDescending(_view.sortBy) ? '' : ', reversed'}',
      if (_view.watch == WatchFilter.unwatched) 'not watched',
      if (_view.watch == WatchFilter.watched) 'watched',
      if (_view.format == FormatFilter.dvd) 'DVD',
      if (_view.format == FormatFilter.bluray) 'Blu-ray',
      if (_view.format == FormatFilter.hddvd) 'HD DVD',
      if (_view.format == FormatFilter.vcd) 'VCD',
      if (_view.type == TypeFilter.films) 'films',
      if (_view.type == TypeFilter.series) 'TV series',
      if (_view.missingInfo) 'missing film information',
    ];
    return Text(parts.join(' · '),
        style: t.textTheme.labelMedium?.copyWith(color: t.colorScheme.onSurfaceVariant),
        overflow: TextOverflow.ellipsis);
  }

  // ---- Mobile: a compact bar, library tabs, search on demand -----------------

  Widget _buildMobile() {
    final t = Theme.of(context);
    final discs = _shown(_library);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        titleSpacing: _searching ? 0 : null,
        leading: _searching
            ? IconButton(
                tooltip: 'Close search',
                icon: const Icon(Icons.arrow_back),
                onPressed: () => setState(() {
                  _searching = false;
                  _query = '';
                  _searchText.clear();
                }),
              )
            : null,
        title: _searching
            ? TextField(
                controller: _searchText,
                focusNode: _searchFocus,
                decoration: const InputDecoration(
                    hintText: 'Title, year, director, cast…', border: InputBorder.none),
                onChanged: (v) => setState(() => _query = v),
              )
            : const Text('BeamDisc'),
        actions: [
          if (!_searching)
            IconButton(
              tooltip: 'Search',
              iconSize: 26,
              icon: const Icon(Icons.search),
              onPressed: _openSearch,
            ),
          _sortFilterButton(size: 26),
          ActivityButton(activity: _activity, size: 26),
          PopupMenuButton<String>(
            tooltip: 'More',
            icon: const Icon(Icons.more_vert, size: 26),
            onSelected: (v) => switch (v) {
              'rescan' => _rescan(),
              _ => _settings(),
            },
            itemBuilder: (_) => [
              if (widget.api.isAdmin) const PopupMenuItem(value: 'rescan', child: Text('Look for new discs')),
              const PopupMenuItem(value: 'settings', child: Text('Settings')),
            ],
          ),
          _accountButton(),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_libraries.length > 1)
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: clearOfSystemBars(context, const EdgeInsets.symmetric(horizontal: 12)).copyWith(bottom: 0),
              children: [
                _chip('Everything', _count(null), null),
                for (final l in _libraries) _chip(l.name, _count(l.id), l.id),
              ],
            ),
          ),
        if (_discs.isNotEmpty)
          Padding(
            padding: clearOfSystemBars(context, const EdgeInsets.fromLTRB(16, 0, 16, 4)).copyWith(bottom: 4),
            child: _viewSummary(t, discs.length),
          ),
        Expanded(child: _content(discs, extent: 132, spacing: 12)),
      ]),
    );
  }

  Widget _chip(String label, int count, int? id) => Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          label: Text('$label  $count'),
          selected: _library == id,
          onSelected: (_) => setState(() => _library = id),
        ),
      );

  // ---- TV: library tabs; home rows or a library's grid, driven by the remote -

  Widget _buildTv() {
    final t = Theme.of(context);
    final q = _query.trim();
    final rows = <(String, List<TitleGroup>)>[];
    final home = _library == null && q.isEmpty;
    if (home) {
      final everything = _shown(null);
      if (everything.length > 12 && _view.filters == 0) {
        final recent = [...everything]..sort((a, b) => b.added.compareTo(a.added));
        rows.add(('Recently added', recent.take(15).toList()));
      }
      for (final l in _libraries) {
        final ds = _shown(l.id);
        if (ds.isNotEmpty) rows.add((l.name, ds));
      }
    }
    final grid = _shown(_library);
    final empty = _loading || _error != null || _libraries.isEmpty || (home ? rows.isEmpty : grid.isEmpty);
    return Scaffold(
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // Kept clear of the screen's edges: TVs can crop them.
          Padding(
            padding: const EdgeInsets.fromLTRB(56, 28, 48, 4),
            child: Row(children: [
              const BeamDiscLogo(size: 40),
              const SizedBox(width: 14),
              Text('BeamDisc', style: t.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(width: 32),
              if (_searching)
                Expanded(
                  child: TextField(
                    controller: _searchText,
                    focusNode: _searchFocus,
                    style: const TextStyle(fontSize: 20),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Title, year, director, cast…',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => setState(() => _query = v),
                  ),
                )
              else
                const Spacer(),
              _TvButton(
                icon: _searching ? Icons.close : Icons.search,
                label: _searching ? 'Close search' : 'Search',
                onPressed: () {
                  if (!_searching) return _openSearch();
                  setState(() {
                    _searching = false;
                    _query = '';
                    _searchText.clear();
                  });
                },
              ),
              _sortFilterButton(tv: true),
              ActivityButton(activity: _activity, size: 30, tv: true),
              if (widget.api.isAdmin)
                _TvButton(icon: Icons.refresh, label: 'Look for new discs', onPressed: _scanning ? null : _rescan),
              _TvButton(icon: Icons.settings_outlined, label: 'Settings', onPressed: _settings),
              _accountButton(),
            ]),
          ),
          // The libraries, as tabs: Home shows a row of each.
          if (_libraries.isNotEmpty)
            SizedBox(
              height: 64,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 52, vertical: 8),
                children: [
                  _TvTab(label: 'Home', selected: _library == null, onPressed: () => setState(() => _library = null)),
                  for (final l in _libraries)
                    _TvTab(
                      label: '${l.name}  ${_count(l.id)}',
                      selected: _library == l.id,
                      onPressed: () => setState(() => _library = l.id),
                    ),
                ],
              ),
            ),
          Expanded(
            child: empty || !home
                ? FocusTraversalGroup(
                    policy: NoSkipPolicy(requestFocusCallback: _tvFocus),
                    child: _content(home ? const [] : grid,
                        extent: 220, spacing: 28, padding: const EdgeInsets.fromLTRB(56, 16, 56, 40)),
                  )
                : FocusTraversalGroup(
                    // The focused case is scrolled to the middle of the screen,
                    // so the row above and below stay in view.
                    policy: NoSkipPolicy(requestFocusCallback: _tvFocus),
                    child: ListView(
                      padding: const EdgeInsets.only(bottom: 40),
                      children: [
                        for (var r = 0; r < rows.length; r++) _tvRow(rows[r].$1, rows[r].$2, first: r == 0),
                      ],
                    ),
                  ),
          ),
        ]),
      ),
    );
  }

  static void _tvFocus(FocusNode node,
      {double? alignment, ScrollPositionAlignmentPolicy? alignmentPolicy, Curve? curve, Duration? duration}) {
    node.requestFocus();
    final ctx = node.context;
    if (ctx != null) {
      Scrollable.ensureVisible(ctx,
          alignment: 0.5, duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
    }
  }

  Widget _tvRow(String title, List<TitleGroup> discs, {required bool first}) {
    final t = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(56, 12, 56, 8),
        child: Text('$title  ·  ${discs.length}',
            style: t.textTheme.titleLarge?.copyWith(color: Colors.white70, fontWeight: FontWeight.w600)),
      ),
      SizedBox(
        height: 44 + _caseHeight(context, 190),
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          // Room around the cases for the focused one to grow into.
          padding: const EdgeInsets.symmetric(horizontal: 56, vertical: 22),
          itemCount: discs.length,
          separatorBuilder: (_, __) => const SizedBox(width: 28),
          itemBuilder: (_, i) => SizedBox(
            width: 190,
            child: _case(discs[i], autofocus: first && i == 0, focusScale: 1.1),
          ),
        ),
      ),
    ]);
  }

  // ---- Desktop: libraries down the side, the shelf as a grid ----------------

  Widget _buildDesktop() {
    final t = Theme.of(context);
    final discs = _shown(_library);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Row(children: [BeamDiscLogo(size: 28), SizedBox(width: 10), Text('BeamDisc')]),
        actions: [
          SizedBox(
            width: 300,
            child: TextField(
              controller: _searchText,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'Title, year, director, cast…',
                isDense: true,
                border: const OutlineInputBorder(),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => setState(() {
                          _searchText.clear();
                          _query = '';
                        }),
                      ),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          const SizedBox(width: 8),
          _sortFilterButton(),
          if (widget.api.isAdmin)
            IconButton(
              tooltip: 'Look for new discs',
              onPressed: _scanning ? null : _rescan,
              icon: const Icon(Icons.refresh),
            ),
          ActivityButton(activity: _activity),
          IconButton(tooltip: 'Settings', onPressed: _settings, icon: const Icon(Icons.settings_outlined)),
          _accountButton(),
          const SizedBox(width: 8),
        ],
      ),
      body: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_libraries.isNotEmpty) _sidebar(t),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
              child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                Text(_placeName, style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(width: 16),
                if (_discs.isNotEmpty) Expanded(child: _viewSummary(t, discs.length)),
              ]),
            ),
            Expanded(child: _content(discs, extent: 190, spacing: 20)),
            // Where the server is, is the admins' business.
            if (widget.api.isAdmin)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Text(widget.api.base.authority,
                  style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _sidebar(ThemeData t) => Container(
        width: 230,
        margin: clearOfSystemBars(context, const EdgeInsets.fromLTRB(12, 4, 0, 12)).copyWith(right: 0),
        decoration: BoxDecoration(
          color: t.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
        ),
        child: ListView(padding: const EdgeInsets.symmetric(vertical: 10), children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
            child: Text('LIBRARIES',
                style: t.textTheme.labelSmall?.copyWith(letterSpacing: 1.2, color: t.colorScheme.onSurfaceVariant)),
          ),
          _sideItem(t, Icons.home_outlined, 'Everything', _count(null), null),
          for (final l in _libraries)
            _sideItem(t, l.kind == LibraryKind.tv ? Icons.tv_outlined : Icons.movie_outlined, l.name, _count(l.id), l.id),
          if (widget.api.isAdmin) ...[
            const Divider(indent: 16, endIndent: 16, height: 24),
            ListTile(
              dense: true,
              leading: const Icon(Icons.add, size: 20),
              title: const Text('Manage libraries'),
              onTap: _manageLibraries,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
          ],
        ]),
      );

  Widget _sideItem(ThemeData t, IconData icon, String label, int count, int? id) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
        child: ListTile(
          dense: true,
          selected: _library == id,
          selectedTileColor: t.colorScheme.primary.withValues(alpha: 0.16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          leading: Icon(icon, size: 20),
          title: Text(label, overflow: TextOverflow.ellipsis),
          trailing: Text('$count', style: t.textTheme.labelMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
          onTap: () => setState(() => _library = id),
        ),
      );

  Widget _message(IconData icon, String text, {(String, VoidCallback)? action}) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Text(text, textAlign: TextAlign.center),
            ),
            if (action != null) ...[
              const SizedBox(height: 16),
              OutlinedButton(onPressed: action.$2, child: Text(action.$1)),
            ],
          ]),
        ),
      );
}

/// A round icon button for the TV header, with a clear focus ring.
class _TvButton extends StatelessWidget {
  const _TvButton({required this.icon, required this.label, required this.onPressed, this.badge = 0});
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final int badge;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: IconButton(
          tooltip: label,
          iconSize: 30,
          onPressed: onPressed,
          icon: badge == 0 ? Icon(icon) : Badge(label: Text('$badge'), child: Icon(icon)),
          style: IconButton.styleFrom(
            padding: const EdgeInsets.all(12),
          ).copyWith(
            side: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.focused)
                ? BorderSide(color: Theme.of(context).colorScheme.primary, width: 3)
                : BorderSide.none),
          ),
        ),
      );
}

/// A library tab on the TV shelf: a pill that lights up when chosen and
/// shows a ring when the remote is on it.
class _TvTab extends StatelessWidget {
  const _TvTab({required this.label, required this.selected, required this.onPressed});
  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
          backgroundColor: selected ? c.primary : c.surfaceContainerHigh,
          foregroundColor: selected ? c.onPrimary : c.onSurface,
          textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          shape: const StadiumBorder(),
        ).copyWith(
          side: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.focused) ? BorderSide(color: c.onSurface, width: 3) : BorderSide.none),
        ),
        child: Text(label),
      ),
    );
  }
}
