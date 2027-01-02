// The server's Dashboard (admins): figures about the library and what's
// been watched, the server's log, and server controls.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../api.dart';
import '../input/arrow_focus.dart';
import '../metadata/matcher.dart';
import '../system_insets.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, required this.api, this.onShelfChanged, this.initialTab = 0});
  final BeamDiscApi api;
  final int initialTab;

  /// After a rescan started here, so the shelf can reload.
  final VoidCallback? onShelfChanged;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  Map<String, dynamic>? _stats;
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final s = await widget.api.dashboard();
      if (mounted) setState(() { _stats = s; _error = null; });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final today = _stats?['today'] as Map<String, dynamic>?;
    final errors = (today?['errors'] as num?)?.toInt() ?? 0;
    final warnings = (today?['warnings'] as num?)?.toInt() ?? 0;
    return DefaultTabController(
      length: 3,
      initialIndex: widget.initialTab,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Dashboard'),
          actions: [
            IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load),
          ],
          bottom: TabBar(tabs: [
            const Tab(icon: Icon(Icons.insights_outlined), text: 'Overview'),
            Tab(
              icon: Badge(
                isLabelVisible: errors + warnings > 0,
                backgroundColor: errors > 0 ? Theme.of(context).colorScheme.error : Colors.amber.shade700,
                label: Text('${errors > 0 ? errors : warnings}'),
                child: const Icon(Icons.receipt_long_outlined),
              ),
              text: 'Log',
            ),
            const Tab(icon: Icon(Icons.dns_outlined), text: 'Server'),
          ]),
        ),
        body: _stats == null
            ? Center(child: _error == null ? const CircularProgressIndicator() : _ErrorText(_error!, onRetry: _load))
            : TabBarView(children: [
                _Overview(stats: _stats!, errors: errors, warnings: warnings),
                _LogView(api: widget.api),
                _ServerView(api: widget.api, stats: _stats!, onChanged: () {
                  _load();
                  widget.onShelfChanged?.call();
                }),
              ]),
      ),
    );
  }
}

class _ErrorText extends StatelessWidget {
  const _ErrorText(this.message, {required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
      ]);
}

// ---- Overview -----------------------------------------------------------------

int _n(Object? v) => v is num ? v.toInt() : 0;

String _hours(int seconds) {
  if (seconds < 3600) return '${(seconds / 60).round()} min';
  final h = seconds / 3600;
  return h < 10 ? '${h.toStringAsFixed(1)} h' : '${h.round()} h';
}

String _bytes(int b) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = b.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v < 10 && i > 0 ? v.toStringAsFixed(1) : v.round()} ${units[i]}';
}

class _Overview extends StatelessWidget {
  const _Overview({required this.stats, required this.errors, required this.warnings});
  final Map<String, dynamic> stats;
  final int errors;
  final int warnings;

  @override
  Widget build(BuildContext context) {
    final lib = stats['library'] as Map<String, dynamic>? ?? const {};
    final info = stats['info'] as Map<String, dynamic>? ?? const {};
    final plays = stats['plays'] as Map<String, dynamic>? ?? const {};
    final users = stats['users'] as Map<String, dynamic>? ?? const {};
    final discs = _n(lib['discs']);
    final known = _n(info['matched']) + _n(info['edited']);
    final missing = (lib['libraries'] as List? ?? const []).whereType<Map>().where((l) => l['found'] == false).toList();
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 900;
      final cards = <Widget>[
        _Card(title: 'Watching, last 30 days', child: _DaysChart(days: plays['days'] as List? ?? const [])),
        _Card(title: 'Film information', child: _InfoBar(info: info)),
        _Card(title: 'Most played', child: _Ranked(rows: plays['top'] as List? ?? const [], label: (r) => '${r['title']}')),
        _Card(title: 'By person', child: _Ranked(rows: plays['users'] as List? ?? const [], label: (r) => '${r['name']}')),
        _Card(title: 'Libraries', child: _Libraries(libs: lib['libraries'] as List? ?? const [])),
        _Card(title: 'Recently added', child: _Recent(rows: lib['recent'] as List? ?? const [])),
      ];
      return ListView(padding: clearOfSystemBars(context, const EdgeInsets.all(16)), children: [
        if (errors > 0 || warnings > 0 || missing.isNotEmpty)
          _Alert(errors: errors, warnings: warnings, missing: missing.length),
        Wrap(spacing: 12, runSpacing: 12, children: [
          _Tile(Icons.album_outlined, '$discs', 'Discs', '${_n(lib['dvd'])} DVD · ${_n(lib['bluray'])} Blu-ray${_n(lib['hddvd']) > 0 ? ' · ${_n(lib['hddvd'])} HD DVD' : ''}${_n(lib['vcd']) > 0 ? ' · ${_n(lib['vcd'])} VCD' : ''}'),
          _Tile(Icons.movie_outlined, '${_n(lib['films'])}', 'Films',
              _n(lib['shows']) > 0 ? '${_n(lib['shows'])} TV series' : 'No TV series'),
          _Tile(Icons.storage_outlined, _bytes(_n(lib['bytes'])), 'Disc images', 'Folders not counted'),
          _Tile(Icons.info_outline, discs == 0 ? '–' : '${(100 * known / discs).round()}%', 'Identified',
              '${_n(info['unmatched'])} not found'),
          _Tile(Icons.play_circle_outline, '${_n(plays['plays'])}', 'Plays', '${_hours(_n(plays['seconds']))} watched'),
          _Tile(Icons.people_outline, '${_n(users['count'])}', 'Users',
              '${_n(users['admins'])} admin${_n(users['admins']) == 1 ? '' : 's'} · ${_n(plays['playing'])} watching now'),
          if (_n(lib['encrypted']) > 0)
            _Tile(Icons.lock_outline, '${_n(lib['encrypted'])}', 'Copy-protected', "Can't be played"),
        ]),
        const SizedBox(height: 12),
        if (wide)
          for (var i = 0; i < cards.length; i += 2)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: IntrinsicHeight(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(child: cards[i]),
                  const SizedBox(width: 12),
                  Expanded(child: i + 1 < cards.length ? cards[i + 1] : const SizedBox()),
                ]),
              ),
            )
        else
          for (final c in cards) Padding(padding: const EdgeInsets.only(bottom: 12), child: c),
      ]);
    });
  }
}

class _Alert extends StatelessWidget {
  const _Alert({required this.errors, required this.warnings, required this.missing});
  final int errors;
  final int warnings;
  final int missing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final parts = [
      if (errors > 0) '$errors error${errors == 1 ? '' : 's'}',
      if (warnings > 0) '$warnings warning${warnings == 1 ? '' : 's'}',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: errors > 0 ? scheme.errorContainer : scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(12),
        child: ListTile(
          leading: Icon(errors > 0 ? Icons.error_outline : Icons.warning_amber_rounded),
          title: Text([
            if (parts.isNotEmpty) '${parts.join(' and ')} today',
            if (missing > 0) '$missing library folder${missing == 1 ? '' : 's'} not found',
          ].join(' · ')),
          subtitle: const Text('See the Log tab for details.'),
          onTap: () => DefaultTabController.of(context).animateTo(1),
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile(this.icon, this.value, this.label, this.detail);
  final IconData icon;
  final String value;
  final String label;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return SizedBox(
      width: 200,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(icon, size: 18, color: t.colorScheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Text(label, style: t.textTheme.labelLarge?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            ]),
            const SizedBox(height: 6),
            Text(value, style: t.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w600)),
            Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
          ]),
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => ReadStop(
        child: Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              child,
            ]),
          ),
        ),
      );
}

/// Hours watched each day: one bar a day, the latest on the right.
class _DaysChart extends StatelessWidget {
  const _DaysChart({required this.days});
  final List days;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final rows = days.whereType<Map>().toList();
    final top = rows.fold<int>(0, (m, r) => _n(r['seconds']) > m ? _n(r['seconds']) : m);
    final total = rows.fold<int>(0, (s, r) => s + _n(r['seconds']));
    if (top == 0) {
      return SizedBox(height: 140, child: Center(child: Text('Nothing watched in the last 30 days',
          style: TextStyle(color: t.colorScheme.onSurfaceVariant))));
    }
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('${_hours(total)} in total · busiest day ${_hours(top)}', style: muted),
      const SizedBox(height: 10),
      SizedBox(
        height: 120,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (final r in rows)
            Expanded(
              child: Tooltip(
                message: '${_dayLabel('${r['day']}')}: ${_hours(_n(r['seconds']))}, ${_n(r['plays'])} play${_n(r['plays']) == 1 ? '' : 's'}',
                child: Container(
                  // The whole column answers the hover, not only the bar.
                  color: Colors.transparent,
                  alignment: Alignment.bottomCenter,
                  padding: const EdgeInsets.symmetric(horizontal: 1),
                  child: FractionallySizedBox(
                    heightFactor: _n(r['seconds']) == 0 ? 0 : (_n(r['seconds']) / top).clamp(0.03, 1.0),
                    child: Container(
                      decoration: BoxDecoration(
                        color: t.colorScheme.primary,
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      ),
      Divider(height: 1, color: t.colorScheme.outlineVariant),
      const SizedBox(height: 4),
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(_dayLabel('${rows.first['day']}'), style: muted),
        Text('Today', style: muted),
      ]),
    ]);
  }
}

String _dayLabel(String day) {
  final d = DateTime.tryParse(day);
  if (d == null) return day;
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day} ${months[d.month - 1]}';
}

/// How many discs have film information, as one segmented bar with a key.
class _InfoBar extends StatelessWidget {
  const _InfoBar({required this.info});
  final Map<String, dynamic> info;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final parts = [
      ('Found on TMDB', _n(info['matched']), t.colorScheme.primary, Icons.check_circle_outline),
      ('Edited by hand', _n(info['edited']), t.colorScheme.tertiary, Icons.edit_outlined),
      ('Not found', _n(info['unmatched']), Colors.amber.shade600, Icons.help_outline),
      ('Not looked up yet', _n(info['waiting']), t.colorScheme.outline, Icons.hourglass_empty),
    ];
    final total = parts.fold<int>(0, (s, p) => s + p.$2);
    if (total == 0) return const Text('No discs yet');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: SizedBox(
          height: 14,
          child: Row(children: [
            for (final p in parts.where((p) => p.$2 > 0))
              Expanded(
                flex: p.$2,
                child: Tooltip(
                  message: '${p.$1}: ${p.$2}',
                  child: Container(
                    margin: const EdgeInsets.only(right: 2),
                    color: p.$3,
                  ),
                ),
              ),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      for (final p in parts)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            Container(width: 10, height: 10, decoration: BoxDecoration(color: p.$3, borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 8),
            Icon(p.$4, size: 16, color: t.colorScheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Expanded(child: Text(p.$1)),
            Text('${p.$2}', style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
            SizedBox(
              width: 48,
              child: Text('${(100 * p.$2 / total).round()}%', textAlign: TextAlign.right,
                  style: TextStyle(color: t.colorScheme.onSurfaceVariant)),
            ),
          ]),
        ),
      if (_n(info['unmatched']) > 0) ...[
        const SizedBox(height: 8),
        Text("Discs that weren't found: open each one and use ⋮ › Identify.",
            style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
      ],
    ]);
  }
}

/// A ranked list with a bar for each row's share of the top row.
class _Ranked extends StatelessWidget {
  const _Ranked({required this.rows, required this.label});
  final List rows;
  final String Function(Map) label;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final list = rows.whereType<Map>().toList();
    if (list.isEmpty) {
      return Text('Nothing played yet', style: TextStyle(color: t.colorScheme.onSurfaceVariant));
    }
    final top = list.fold<int>(1, (m, r) => _n(r['seconds']) > m ? _n(r['seconds']) : m);
    return Column(children: [
      for (final r in list)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(label(r), maxLines: 1, overflow: TextOverflow.ellipsis)),
              const SizedBox(width: 8),
              Text('${_n(r['plays'])} play${_n(r['plays']) == 1 ? '' : 's'} · ${_hours(_n(r['seconds']))}',
                  style: TextStyle(color: t.colorScheme.onSurfaceVariant)),
            ]),
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: _n(r['seconds']) / top,
                minHeight: 4,
                backgroundColor: t.colorScheme.surfaceContainerHighest,
              ),
            ),
          ]),
        ),
    ]);
  }
}

class _Libraries extends StatelessWidget {
  const _Libraries({required this.libs});
  final List libs;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final list = libs.whereType<Map>().toList();
    if (list.isEmpty) return const Text('No libraries yet: add one in Settings › Libraries.');
    return Column(children: [
      for (final l in list)
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(l['found'] == false ? Icons.folder_off_outlined : Icons.folder_outlined,
              color: l['found'] == false ? t.colorScheme.error : null),
          title: Text('${l['name']}'),
          subtitle: l['found'] == false ? const Text("Folder not found: is the drive connected?") : null,
          trailing: Text('${_n(l['discs'])} discs'),
        ),
    ]);
  }
}

class _Recent extends StatelessWidget {
  const _Recent({required this.rows});
  final List rows;

  @override
  Widget build(BuildContext context) {
    final list = rows.whereType<Map>().toList();
    if (list.isEmpty) return const Text('No discs yet');
    return Column(children: [
      for (final r in list)
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text('${r['title']}', maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: Text(_ago(DateTime.fromMillisecondsSinceEpoch(_n(r['added']) * 1000))),
        ),
    ]);
  }
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  if (d.inDays < 60) return '${d.inDays} day${d.inDays == 1 ? '' : 's'} ago';
  return '${_dayLabel(t.toIso8601String().substring(0, 10))} ${t.year}';
}

// ---- Log ------------------------------------------------------------------------

const _categories = {
  'server': 'Server',
  'scan': 'Scans',
  'disc': 'Discs',
  'lookup': 'Film information',
  'playback': 'Playback',
  'account': 'Sign-ins',
  'app': 'App errors',
};

class _LogView extends StatefulWidget {
  const _LogView({required this.api});
  final BeamDiscApi api;

  @override
  State<_LogView> createState() => _LogViewState();
}

class _LogViewState extends State<_LogView> with AutomaticKeepAliveClientMixin {
  List<LogEvent>? _events;
  List<String> _days = const [];
  String? _day; // null: today
  String? _error;
  String? _level; // null: all
  String? _category; // null: all
  String _search = '';
  Timer? _timer;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_day == null || _day == (_days.isEmpty ? null : _days.first)) _load();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final (ev, days) = await widget.api.logs(day: _day);
      if (mounted) setState(() { _events = ev; _days = days; _error = null; });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  List<LogEvent> get _shown => (_events ?? const []).where((e) {
        if (_level != null && e.level != _level) return false;
        if (_category != null && e.category != _category) return false;
        if (_search.isEmpty) return true;
        final q = _search.toLowerCase();
        return e.message.toLowerCase().contains(q) || (e.user?.toLowerCase().contains(q) ?? false);
      }).toList();

  void _copy() {
    final lines = _shown.reversed.map((e) =>
        '${e.time.toIso8601String().substring(0, 19).replaceFirst('T', ' ')}  ${e.level.toUpperCase().padRight(7)}  '
        '${e.category.padRight(8)}  ${e.message}${e.user == null ? '' : '  [${e.user}]'}');
    Clipboard.setData(ClipboardData(text: lines.join('\n')));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Copied ${_shown.length} log entries')));
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final t = Theme.of(context);
    final shown = _shown;
    final counts = <String, int>{};
    for (final e in _events ?? const <LogEvent>[]) {
      counts[e.level] = (counts[e.level] ?? 0) + 1;
    }
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          DropdownButton<String?>(
            value: _day,
            hint: const Text('Today'),
            items: [
              const DropdownMenuItem(value: null, child: Text('Today')),
              for (final d in _days.skip(1)) DropdownMenuItem(value: d, child: Text(d)),
            ],
            onChanged: (d) {
              setState(() { _day = d; _events = null; });
              _load();
            },
          ),
          for (final l in const [null, 'error', 'warning', 'success', 'info'])
            ChoiceChip(
              avatar: l == null ? null : Icon(_levelIcon(l), size: 18, color: _levelColor(l, t)),
              label: Text(l == null
                  ? 'All'
                  : '${const {'error': 'Errors', 'warning': 'Warnings', 'success': 'Successes', 'info': 'Info'}[l]}'
                      ' ${counts[l] ?? 0}'),
              selected: _level == l,
              onSelected: (_) => setState(() => _level = l),
            ),
          DropdownButton<String?>(
            value: _category,
            hint: const Text('Everything'),
            items: [
              const DropdownMenuItem(value: null, child: Text('Everything')),
              for (final c in _categories.entries) DropdownMenuItem(value: c.key, child: Text(c.value)),
            ],
            onChanged: (c) => setState(() => _category = c),
          ),
          SizedBox(
            width: 220,
            child: TextField(
              decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.search), hintText: 'Search the log'),
              onChanged: (s) => setState(() => _search = s.trim()),
            ),
          ),
          IconButton(tooltip: 'Copy what is shown', icon: const Icon(Icons.copy_all_outlined), onPressed: shown.isEmpty ? null : _copy),
        ]),
      ),
      const Divider(height: 1),
      Expanded(
        child: _events == null
            ? Center(child: _error == null ? const CircularProgressIndicator() : _ErrorText(_error!, onRetry: _load))
            : shown.isEmpty
                ? Center(child: Text(_events!.isEmpty ? 'Nothing logged this day' : 'Nothing matches',
                    style: TextStyle(color: t.colorScheme.onSurfaceVariant)))
                : ListView.separated(
                    itemCount: shown.length,
                    separatorBuilder: (_, __) => const Divider(height: 1, indent: 56),
                    itemBuilder: (context, i) => ReadStop(child: _LogRow(shown[i])),
                  ),
      ),
      Padding(
        padding: const EdgeInsets.all(8),
        child: Text('A new log is started every day (UTC) and kept for 90 days on the server.',
            style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
      ),
    ]);
  }
}

IconData _levelIcon(String level) => switch (level) {
      'error' => Icons.error_outline,
      'warning' => Icons.warning_amber_rounded,
      'success' => Icons.check_circle_outline,
      _ => Icons.info_outline,
    };

Color _levelColor(String level, ThemeData t) => switch (level) {
      'error' => t.colorScheme.error,
      'warning' => Colors.amber.shade600,
      'success' => Colors.green.shade400,
      _ => t.colorScheme.onSurfaceVariant,
    };

class _LogRow extends StatelessWidget {
  const _LogRow(this.e);
  final LogEvent e;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final time = '${e.time.hour.toString().padLeft(2, '0')}:${e.time.minute.toString().padLeft(2, '0')}'
        ':${e.time.second.toString().padLeft(2, '0')}';
    return ListTile(
      leading: Icon(_levelIcon(e.level), color: _levelColor(e.level, t)),
      title: SelectableText(e.message),
      subtitle: Text([time, _categories[e.category] ?? e.category, if (e.user != null) e.user!].join(' · ')),
    );
  }
}

// ---- Server ---------------------------------------------------------------------

class _ServerView extends StatefulWidget {
  const _ServerView({required this.api, required this.stats, required this.onChanged});
  final BeamDiscApi api;
  final Map<String, dynamic> stats;
  final VoidCallback onChanged;

  @override
  State<_ServerView> createState() => _ServerViewState();
}

class _ServerViewState extends State<_ServerView> {
  bool _busy = false;
  String? _status;

  Future<bool> _confirm(String title, String body, String action, {bool danger = false}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(autofocus: true, onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: danger ? FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error) : null,
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _rescan(bool full) async {
    if (full &&
        !await _confirm('Force rescan?',
            'The server reads every library folder and disc image again, so moved, renamed or replaced discs '
                'show up as they are now, and discs without film information are looked up again.',
            'Rescan')) {
      return;
    }
    String msg;
    try {
      final started = await widget.api.rescan(full: full);
      if (full) AutoMatcher.retryNext = true;
      msg = started ? 'Rescan started.' : 'A scan is already running.';
      widget.onChanged();
    } on ApiException catch (e) {
      msg = e.message;
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _restart() async {
    if (!await _confirm('Restart the server?',
        'Anyone watching will be interrupted for a few seconds while the server restarts.', 'Restart')) {
      return;
    }
    setState(() { _busy = true; _status = 'Restarting…'; });
    try {
      await widget.api.restartServer();
    } on ApiException catch (e) {
      setState(() { _busy = false; _status = e.message; });
      return;
    }
    // Wait for the old server to go and the new one to answer.
    await Future<void>.delayed(const Duration(seconds: 2));
    final until = DateTime.now().add(const Duration(seconds: 40));
    while (mounted && DateTime.now().isBefore(until)) {
      try {
        await widget.api.info();
        if (!mounted) return;
        setState(() { _busy = false; _status = 'The server restarted.'; });
        widget.onChanged();
        return;
      } catch (_) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
    if (mounted) {
      setState(() { _busy = false; _status = "The server hasn't come back yet. Check the computer it runs on."; });
    }
  }

  Future<void> _shutdown() async {
    if (!await _confirm('Shut down the server?',
        "Nobody can browse or watch until it's started again on the computer it runs on. "
            "BeamDisc can't start it again from here.",
        'Shut down', danger: true)) {
      return;
    }
    try {
      await widget.api.shutdownServer();
      if (mounted) setState(() => _status = 'The server has shut down. Start it again on the computer it runs on.');
    } on ApiException catch (e) {
      if (mounted) setState(() => _status = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = widget.stats['server'] as Map<String, dynamic>? ?? const {};
    final lib = widget.stats['library'] as Map<String, dynamic>? ?? const {};
    final last = lib['last_scan'] as Map<String, dynamic>?;
    final up = Duration(seconds: _n(s['now']) - _n(s['started']));
    String uptime() {
      if (up.inDays > 0) return '${up.inDays} d ${up.inHours % 24} h';
      if (up.inHours > 0) return '${up.inHours} h ${up.inMinutes % 60} min';
      return '${up.inMinutes} min';
    }

    Widget row(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            SizedBox(width: 160, child: Text(k, style: TextStyle(color: t.colorScheme.onSurfaceVariant))),
            Expanded(child: SelectableText(v)),
          ]),
        );

    return ListView(padding: clearOfSystemBars(context, const EdgeInsets.all(16)), children: [
      _Card(
        title: 'This server',
        child: Column(children: [
          row('Name', '${s['name']}'),
          row('Address', widget.api.base.authority),
          row('Version', 'BeamDisc ${s['version']}'),
          row('Running on', const {'windows': 'Windows', 'linux': 'Linux', 'macos': 'macOS'}[s['os']] ?? '${s['os']}'),
          row('Up for', uptime()),
          row('Library', lib['scanning'] == true ? 'Scanning now' : 'Idle'),
          row('Last scan', last == null
              ? 'Not yet'
              : '${last['full'] == true ? 'Full rescan' : 'Scan'}: ${_n(last['discs'])} discs, ${_n(last['folders'])} folders, '
                  '${_n(last['ms']) < 1000 ? '${_n(last['ms'])} ms' : '${(_n(last['ms']) / 1000).toStringAsFixed(1)} s'}'),
          row('Logs kept', '${_n(s['keep_days'])} days, a new file each day'),
        ]),
      ),
      const SizedBox(height: 12),
      _Card(
        title: 'Library',
        child: Wrap(spacing: 12, runSpacing: 12, children: [
          OutlinedButton.icon(onPressed: _busy ? null : () => _rescan(false),
              icon: const Icon(Icons.refresh), label: const Text('Look for new discs')),
          OutlinedButton.icon(onPressed: _busy ? null : () => _rescan(true),
              icon: const Icon(Icons.manage_search), label: const Text('Force rescan')),
        ]),
      ),
      const SizedBox(height: 12),
      _Card(
        title: 'Server',
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 12, runSpacing: 12, children: [
            FilledButton.tonalIcon(onPressed: _busy ? null : _restart,
                icon: const Icon(Icons.restart_alt), label: const Text('Restart server')),
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: t.colorScheme.error, foregroundColor: t.colorScheme.onError),
              onPressed: _busy ? null : _shutdown,
              icon: const Icon(Icons.power_settings_new),
              label: const Text('Shut down server'),
            ),
          ]),
          if (_status != null) ...[
            const SizedBox(height: 12),
            Row(children: [
              if (_busy) const Padding(padding: EdgeInsets.only(right: 12),
                  child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
              Expanded(child: Text(_status!)),
            ]),
          ],
        ]),
      ),
    ]);
  }
}
