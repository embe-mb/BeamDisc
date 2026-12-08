import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../api.dart';
import '../metadata/matcher.dart';
import '../settings.dart';
import '../widgets/disc_case.dart';
import 'accounts.dart';
import 'connect.dart';
import 'disc_page.dart';
import 'libraries.dart';
import 'settings_screen.dart';
import 'sign_in.dart';

enum _Sort { title, added }

/// The disc shelf: every disc on the server, as cases. Pick one to open its
/// page.
class ShelfScreen extends StatefulWidget {
  const ShelfScreen({super.key, required this.api});
  final BeamDiscApi api;

  @override
  State<ShelfScreen> createState() => _ShelfScreenState();
}

class _ShelfScreenState extends State<ShelfScreen> {
  List<Library> _libraries = [];
  List<Disc> _discs = [];
  int? _library; // null = all
  _Sort _sort = _Sort.title;
  String _query = '';
  String? _error;
  bool _loading = true;
  bool _scanning = false;
  bool _autoplayed = false;
  // The interface the shelf is drawn for (the same setting as the player's).
  UiMode _ui = UiMode.desktop;
  bool _searching = false;
  late final AutoMatcher _matcher = AutoMatcher(widget.api, onChanged: (_) {
    if (mounted) setState(() {});
  });

  @override
  void initState() {
    super.initState();
    _loadUi();
    _load();
  }

  Future<void> _loadUi() async {
    final ui = await InterfacePrefs.effective();
    if (mounted && ui != _ui) setState(() => _ui = ui);
  }

  @override
  void dispose() {
    _matcher.stop();
    super.dispose();
  }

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

  // Ask the server to look for new discs, then refresh when it's done.
  Future<void> _rescan() async {
    try {
      await widget.api.rescan();
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      return;
    }
    await _waitForScan();
  }

  /// While the server scans, refresh every few seconds so discs show up as
  /// they're found; film information is looked up after each refresh.
  Future<void> _waitForScan() async {
    if (_scanning) return;
    setState(() => _scanning = true);
    try {
      for (var i = 0; i < 600 && mounted; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        final busy = await widget.api.scanning();
        if (!busy) break;
        if (i % 3 == 2) await _load();
      }
      if (mounted) await _load();
    } on ApiException {
      // The next load shows what's wrong.
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _manageLibraries() async {
    final changed = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => LibrariesScreen(api: widget.api)));
    if (!mounted) return;
    await _load();
    if (changed == true) await _waitForScan();
  }

  /// Sign out and go back to the profiles.
  Future<void> _switchUser() async {
    _matcher.stop();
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
      case 'password':
        await showChangePassword(context, widget.api);
      case 'switch':
        await _switchUser();
      case 'server':
        await _changeServer();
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
        const PopupMenuItem(value: 'password', child: ListTile(
            leading: Icon(Icons.key_outlined), title: Text('Change password'))),
        const PopupMenuItem(value: 'switch', child: ListTile(
            leading: Icon(Icons.switch_account_outlined), title: Text('Switch user'))),
        const PopupMenuItem(value: 'server', child: ListTile(
            leading: Icon(Icons.dns_outlined), title: Text('Change server'))),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: ProfileAvatar(name: a?.name ?? '?', size: 32),
      ),
    );
  }

  Future<void> _changeServer() async {
    _matcher.stop();
    await widget.api.logout();
    final saved = await SavedServer.load();
    await SavedServer.forget();
    widget.api.close();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => ConnectScreen(initial: saved)));
  }

  Future<void> _open(Disc d) async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => DiscPage(api: widget.api, disc: d, ui: _ui)));
    if (mounted) setState(() {}); // watched state or metadata may have changed
  }

  Future<void> _play(Disc d, {bool fast = false, DvdStart? start, ResumePoint? resume}) async {
    await playDisc(context, widget.api, d, fast: fast, start: start, resume: resume);
    if (mounted) setState(() {});
  }

  // Developer aid for testing the real app: BEAMDISC_AUTOPLAY=<disc id or
  // path> opens that disc once the shelf has loaded; BEAMDISC_DVD_START=menu
  // or wholeDisc picks the DVD start for it, BEAMDISC_FAST=1 uses Fast Play,
  // BEAMDISC_OPEN=1 opens the disc's page instead of playing.
  void _autoplay() {
    final want = Platform.environment['BEAMDISC_AUTOPLAY'];
    if (_autoplayed || want == null || want.isEmpty) return;
    _autoplayed = true;
    final d = _discs.where((d) => d.id == want || d.path == want).firstOrNull;
    if (d == null) return;
    if (Platform.environment['BEAMDISC_OPEN'] == '1') {
      _open(d);
      return;
    }
    final s = Platform.environment['BEAMDISC_DVD_START'];
    _play(d,
        fast: Platform.environment['BEAMDISC_FAST'] == '1',
        start: s == 'menu' ? DvdStart.menu : s == 'wholeDisc' ? DvdStart.wholeDisc : null);
  }

  Future<void> _discOptions(Disc d, Offset at) async {
    final pick = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        const PopupMenuItem(value: 'authentic', child: ListTile(
            leading: Icon(Icons.album), title: Text('Authentic Play'),
            subtitle: Text('As a disc player would play it'))),
        if (!d.meta.watched && d.meta.resume != null)
          const PopupMenuItem(value: 'resume', child: ListTile(
              leading: Icon(Icons.play_arrow), title: Text('Resume'), subtitle: Text('Where you stopped'))),
        const PopupMenuItem(value: 'fast', child: ListTile(
            leading: Icon(Icons.fast_forward), title: Text('Fast Play'), subtitle: Text('Straight to the film'))),
        const PopupMenuItem(value: 'open', child: ListTile(
            leading: Icon(Icons.info_outline), title: Text('Details'))),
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
        _open(d);
    }
  }

  Future<void> _settings() async {
    final librariesChanged = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => SettingsScreen(api: widget.api, ui: _ui)));
    if (!mounted) return;
    await _loadUi(); // the interface may have changed
    if (librariesChanged == true) {
      await _load();
      await _waitForScan();
    } else if (widget.api.isAdmin) {
      _matcher.run(_discs);
    }
  }

  List<Disc> get _visible {
    final q = _query.trim().toLowerCase();
    final v = _discs
        .where((d) => _library == null || d.library == _library)
        .where((d) => q.isEmpty || d.displayTitle.toLowerCase().contains(q) || d.title.toLowerCase().contains(q))
        .toList();
    if (_sort == _Sort.added) v.sort((a, b) => b.added.compareTo(a.added));
    return v; // the server already sorts by title
  }

  @override
  Widget build(BuildContext context) => switch (_ui) {
        UiMode.tv => _buildTv(),
        UiMode.mobile => _buildMobile(),
        _ => _buildDesktop(),
      };

  /// What fills the shelf: the discs as a grid, or a message when there's
  /// nothing to show.
  Widget _content(List<Disc> discs, {required double extent, required double spacing}) {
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
      return _message(Icons.album_outlined,
          _query.isNotEmpty
              ? 'No discs match "$_query".'
              : _scanning
                  ? 'Looking for discs…'
                  : 'No discs yet. Put .iso files or disc folders (VIDEO_TS / BDMV) in a library folder.');
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: GridView.builder(
        padding: EdgeInsets.all(spacing),
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: extent,
          childAspectRatio: 0.66, // a disc case
          mainAxisSpacing: spacing,
          crossAxisSpacing: spacing,
        ),
        itemCount: discs.length,
        itemBuilder: (_, i) => _case(discs[i], autofocus: i == 0),
      ),
    );
  }

  Widget _case(Disc d, {bool autofocus = false, double focusScale = 1.04}) => DiscCase(
        key: ValueKey(d.id),
        disc: d,
        focusScale: focusScale,
        // Only while the shelf is on top: a covered shelf that rebuilds
        // mustn't take the player's keys.
        autofocus: autofocus && (ModalRoute.of(context)?.isCurrent ?? true),
        onPlay: () => _open(d),
        onOptions: (at) => _discOptions(d, at),
      );

  Widget _libraryChips(EdgeInsets padding) => SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: padding,
          children: [
            _chip('All discs', _discs.length, null),
            for (final l in _libraries) _chip(l.name, l.discCount, l.id),
          ],
        ),
      );

  Widget _scanBadge() => const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12),
        child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
      );

  // ---- Mobile: a compact bar, search on demand, a denser grid ----------------

  Widget _buildMobile() {
    final discs = _visible;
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
                }),
              )
            : null,
        title: _searching
            ? TextField(
                autofocus: true,
                decoration: const InputDecoration(hintText: 'Find a disc', border: InputBorder.none),
                onChanged: (v) => setState(() => _query = v),
              )
            : const Text('BeamDisc'),
        actions: [
          if (_scanning) _scanBadge(),
          if (!_searching)
            IconButton(
              tooltip: 'Find a disc',
              iconSize: 26,
              icon: const Icon(Icons.search),
              onPressed: () => setState(() => _searching = true),
            ),
          PopupMenuButton<String>(
            tooltip: 'More',
            icon: const Icon(Icons.more_vert, size: 26),
            onSelected: (v) => switch (v) {
              'title' => setState(() => _sort = _Sort.title),
              'added' => setState(() => _sort = _Sort.added),
              'rescan' => _rescan(),
              _ => _settings(),
            },
            itemBuilder: (_) => [
              CheckedPopupMenuItem(value: 'title', checked: _sort == _Sort.title, child: const Text('Sort by title')),
              CheckedPopupMenuItem(value: 'added', checked: _sort == _Sort.added, child: const Text('Recently added first')),
              const PopupMenuDivider(),
              if (widget.api.isAdmin) const PopupMenuItem(value: 'rescan', child: Text('Look for new discs')),
              const PopupMenuItem(value: 'settings', child: Text('Settings')),
            ],
          ),
          _accountButton(),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_libraries.length > 1) _libraryChips(const EdgeInsets.symmetric(horizontal: 12)),
        Expanded(child: _content(discs, extent: 132, spacing: 12)),
      ]),
    );
  }

  // ---- TV: rows of cases, driven by the remote ---------------------------------

  Widget _buildTv() {
    final t = Theme.of(context);
    final q = _query.trim();
    final rows = <(String, List<Disc>)>[];
    if (q.isNotEmpty) {
      rows.add(('Results for "$q"', _visible));
    } else {
      if (_discs.length > 12) {
        final recent = [..._discs]..sort((a, b) => b.added.compareTo(a.added));
        rows.add(('Recently added', recent.take(15).toList()));
      }
      for (final l in _libraries) {
        final ds = _discs.where((d) => d.library == l.id).toList();
        if (_sort == _Sort.added) ds.sort((a, b) => b.added.compareTo(a.added));
        if (ds.isNotEmpty) rows.add((l.name, ds));
      }
    }
    final empty = _loading || _error != null || _libraries.isEmpty || rows.every((r) => r.$2.isEmpty);
    return Scaffold(
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // Kept clear of the screen's edges: TVs can crop them.
          Padding(
            padding: const EdgeInsets.fromLTRB(56, 28, 48, 8),
            child: Row(children: [
              Icon(Icons.album, size: 36, color: t.colorScheme.primary),
              const SizedBox(width: 14),
              Text('BeamDisc', style: t.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(width: 32),
              if (_searching)
                Expanded(
                  child: TextField(
                    autofocus: true,
                    style: const TextStyle(fontSize: 20),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Find a disc',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => setState(() => _query = v),
                  ),
                )
              else
                const Spacer(),
              if (_scanning) _scanBadge(),
              _TvButton(
                icon: _searching ? Icons.close : Icons.search,
                label: _searching ? 'Close search' : 'Search',
                onPressed: () => setState(() {
                  _searching = !_searching;
                  if (!_searching) _query = '';
                }),
              ),
              if (widget.api.isAdmin)
                _TvButton(icon: Icons.refresh, label: 'Look for new discs', onPressed: _scanning ? null : _rescan),
              _TvButton(icon: Icons.settings_outlined, label: 'Settings', onPressed: _settings),
              _accountButton(),
            ]),
          ),
          Expanded(
            child: empty
                ? _content(_visible, extent: 220, spacing: 28)
                : FocusTraversalGroup(
                    // The focused case is scrolled to the middle of the screen,
                    // so the row above and below stay in view.
                    policy: ReadingOrderTraversalPolicy(requestFocusCallback: _tvFocus),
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

  Widget _tvRow(String title, List<Disc> discs, {required bool first}) {
    final t = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(56, 20, 56, 0),
        child: Text('$title  ·  ${discs.length}',
            style: t.textTheme.titleLarge?.copyWith(color: Colors.white70, fontWeight: FontWeight.w600)),
      ),
      SizedBox(
        height: 330,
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

  Widget _buildDesktop() {
    final t = Theme.of(context);
    final discs = _visible;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Row(children: [Icon(Icons.album), SizedBox(width: 10), Text('BeamDisc')]),
        actions: [
          SizedBox(
            width: 260,
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Find a disc',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          const SizedBox(width: 8),
          PopupMenuButton<_Sort>(
            tooltip: 'Sort',
            icon: const Icon(Icons.sort),
            initialValue: _sort,
            onSelected: (s) => setState(() => _sort = s),
            itemBuilder: (_) => const [
              PopupMenuItem(value: _Sort.title, child: Text('Title')),
              PopupMenuItem(value: _Sort.added, child: Text('Recently added')),
            ],
          ),
          if (widget.api.isAdmin)
            IconButton(
              tooltip: 'Look for new discs',
              onPressed: _scanning ? null : _rescan,
              icon: _scanning
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh),
            ),
          IconButton(tooltip: 'Settings', onPressed: _settings, icon: const Icon(Icons.settings_outlined)),
          _accountButton(),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_libraries.length > 1)
            SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  _chip('All discs', _discs.length, null),
                  for (final l in _libraries) _chip(l.name, l.discCount, l.id),
                ],
              ),
            ),
          Expanded(child: _content(discs, extent: 190, spacing: 20)),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: Text('${discs.length} discs · ${widget.api.base.authority}',
                style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
          ),
        ],
      ),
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
  const _TvButton({required this.icon, required this.label, required this.onPressed});
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: IconButton(
          tooltip: label,
          iconSize: 30,
          onPressed: onPressed,
          icon: Icon(icon),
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
