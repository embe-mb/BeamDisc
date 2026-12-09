import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'metadata/matcher.dart';

/// Keeps an eye on the server while the shelf is open: what it's doing, who
/// is playing what, and whether the list of discs has changed. Asks every
/// few seconds, more often while the server is busy.
class ServerActivity extends ChangeNotifier {
  ServerActivity(this.api);
  final BeamDiscApi api;

  Activity _now = Activity();
  Activity get now => _now;
  bool _reachable = true;
  bool get reachable => _reachable;
  Timer? _timer;
  bool _stopped = false;

  /// Called when the server's list of discs has changed since last asked.
  VoidCallback? onDiscsChanged;

  void start() {
    _stopped = false;
    _tick();
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
  }

  /// Ask now rather than at the next tick (after starting a scan, say).
  void poke() {
    _timer?.cancel();
    _tick();
  }

  Future<void> _tick() async {
    if (_stopped) return;
    try {
      final a = await api.activity();
      if (_stopped) return;
      final changed = _now.version != 0 && a.version != _now.version;
      _now = a;
      _reachable = true;
      notifyListeners();
      if (changed) onDiscsChanged?.call();
    } on ApiException {
      _reachable = false;
      notifyListeners();
    } on Exception {
      _reachable = false;
      notifyListeners();
    }
    if (_stopped) return;
    _timer?.cancel();
    _timer = Timer(Duration(seconds: _now.busy ? 2 : 5), _tick);
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}

/// The activity button for the top bar: a pulse while anything is going on,
/// a count of the discs being played, and a panel listing it all.
class ActivityButton extends StatelessWidget {
  const ActivityButton({super.key, required this.activity, this.size = 24, this.tv = false});
  final ServerActivity activity;
  final double size;
  final bool tv;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([activity, AutoMatcher.progress]),
      builder: (context, _) {
        final a = activity.now;
        final busy = a.busy || AutoMatcher.progress.value != null;
        final playing = a.playing.length;
        final t = Theme.of(context);
        Widget icon = Icon(Icons.monitor_heart_outlined, size: size);
        if (busy) {
          icon = Stack(alignment: Alignment.center, children: [
            SizedBox(
              width: size + 10,
              height: size + 10,
              child: CircularProgressIndicator(strokeWidth: 2, color: t.colorScheme.primary),
            ),
            Icon(Icons.monitor_heart_outlined, size: size - 4),
          ]);
        }
        if (playing > 0) {
          icon = Badge(
            label: Text('$playing'),
            backgroundColor: t.colorScheme.primary,
            textColor: t.colorScheme.onPrimary,
            child: icon,
          );
        }
        return IconButton(
          tooltip: 'Activity',
          iconSize: size,
          padding: tv ? const EdgeInsets.all(12) : null,
          style: tv
              ? IconButton.styleFrom().copyWith(
                  side: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.focused)
                      ? BorderSide(color: t.colorScheme.primary, width: 3)
                      : BorderSide.none),
                )
              : null,
          icon: icon,
          onPressed: () => showActivityPanel(context, activity, tv: tv),
        );
      },
    );
  }
}

Future<void> showActivityPanel(BuildContext context, ServerActivity activity, {bool tv = false}) {
  activity.poke();
  return showDialog<void>(
    context: context,
    builder: (_) => Dialog(
      alignment: tv ? Alignment.center : Alignment.topRight,
      insetPadding: tv ? const EdgeInsets.all(48) : const EdgeInsets.fromLTRB(24, 64, 16, 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: tv ? 640 : 420, maxHeight: 560),
        child: _ActivityPanel(activity: activity, tv: tv),
      ),
    ),
  );
}

class _ActivityPanel extends StatelessWidget {
  const _ActivityPanel({required this.activity, required this.tv});
  final ServerActivity activity;
  final bool tv;

  static String _clock(int s) {
    final h = s ~/ 3600, m = (s ~/ 60) % 60, sec = s % 60;
    final mm = m.toString().padLeft(h > 0 ? 2 : 1, '0'), ss = sec.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([activity, AutoMatcher.progress]),
      builder: (context, _) {
        final a = activity.now;
        final match = AutoMatcher.progress.value;
        final work = <Widget>[
          if (!activity.reachable)
            const _Row(icon: Icons.cloud_off, title: 'The server isn\'t answering', busy: false),
          if (a.scanning)
            const _Row(icon: Icons.folder_open, title: 'Looking for discs in the library folders', busy: true),
          if (a.probing > 0)
            _Row(
                icon: Icons.album_outlined,
                title: 'Identifying new disc images',
                subtitle: '${a.probing} to go',
                busy: true),
          if (a.structures > 0)
            _Row(
                icon: Icons.list_alt,
                title: 'Reading disc menus, titles and languages',
                subtitle: '${a.structures} discs to go',
                busy: true),
          if (match != null)
            _Row(
              icon: Icons.travel_explore,
              title: 'Looking up film information',
              subtitle: '${match.done + 1} of ${match.total}: ${match.current}',
              busy: true,
              progress: match.total == 0 ? null : match.done / match.total,
            ),
        ];
        return Padding(
          padding: EdgeInsets.all(tv ? 28 : 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text('Activity', style: t.textTheme.titleLarge)),
              IconButton(
                autofocus: true,
                tooltip: 'Close',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ]),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                _heading(t, 'Server'),
                if (work.isEmpty)
                  _Row(
                    icon: Icons.check_circle_outline,
                    title: 'Nothing going on',
                    subtitle: '${a.discs} discs in the libraries',
                    busy: false,
                  )
                else
                  ...work,
                const SizedBox(height: 12),
                _heading(t, 'Now playing'),
                if (a.playing.isEmpty)
                  const _Row(icon: Icons.stop_circle_outlined, title: 'Nobody is watching anything', busy: false)
                else
                  for (final p in a.playing)
                    _Row(
                      icon: p.paused ? Icons.pause_circle_outline : Icons.play_circle_outline,
                      title: p.title,
                      subtitle: [
                        p.user,
                        if (p.dur > 0) '${_clock(p.pos)} of ${_clock(p.dur)}',
                        if (p.paused) 'paused',
                      ].join(' · '),
                      busy: false,
                      progress: p.dur > 0 ? (p.pos / p.dur).clamp(0.0, 1.0) : null,
                    ),
              ]),
            ),
          ]),
        );
      },
    );
  }

  Widget _heading(ThemeData t, String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
        child: Text(text.toUpperCase(),
            style: t.textTheme.labelSmall?.copyWith(letterSpacing: 1.2, color: t.colorScheme.onSurfaceVariant)),
      );
}

class _Row extends StatelessWidget {
  const _Row({required this.icon, required this.title, this.subtitle, required this.busy, this.progress});
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool busy;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 28,
          height: 28,
          child: busy
              ? const Padding(padding: EdgeInsets.all(5), child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(icon, size: 22, color: t.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: t.textTheme.bodyLarge, maxLines: 2, overflow: TextOverflow.ellipsis),
            if (subtitle != null)
              Text(subtitle!,
                  style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
            if (progress != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: LinearProgressIndicator(value: progress, minHeight: 3),
              ),
          ]),
        ),
      ]),
    );
  }
}
