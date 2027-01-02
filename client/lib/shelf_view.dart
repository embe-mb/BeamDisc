import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'titles.dart';

/// What the shelf is sorted by.
enum SortBy {
  name('Name'),
  added('Date added'),
  released('Release date'),
  runtime('Runtime'),
  rating('Rating');

  const SortBy(this.label);
  final String label;
}

enum WatchFilter { all, unwatched, watched }

enum FormatFilter { all, dvd, bluray, hddvd, vcd }

enum TypeFilter { all, films, series }

/// How the shelf is sorted and filtered, remembered between visits.
class ShelfView {
  const ShelfView({
    this.sortBy = SortBy.name,
    this.descending = false,
    this.watch = WatchFilter.all,
    this.format = FormatFilter.all,
    this.type = TypeFilter.all,
    this.missingInfo = false,
  });

  final SortBy sortBy;
  final bool descending;
  final WatchFilter watch;
  final FormatFilter format;
  final TypeFilter type;

  /// Only discs without film information.
  final bool missingInfo;

  /// How many filters narrow the shelf (for the button's badge).
  int get filters =>
      (watch != WatchFilter.all ? 1 : 0) +
      (format != FormatFilter.all ? 1 : 0) +
      (type != TypeFilter.all ? 1 : 0) +
      (missingInfo ? 1 : 0);

  ShelfView copyWith({
    SortBy? sortBy,
    bool? descending,
    WatchFilter? watch,
    FormatFilter? format,
    TypeFilter? type,
    bool? missingInfo,
  }) =>
      ShelfView(
        sortBy: sortBy ?? this.sortBy,
        descending: descending ?? this.descending,
        watch: watch ?? this.watch,
        format: format ?? this.format,
        type: type ?? this.type,
        missingInfo: missingInfo ?? this.missingInfo,
      );

  /// The natural direction for each sort: names A to Z, dates newest first,
  /// runtime longest first, rating best first.
  static bool defaultDescending(SortBy s) => s != SortBy.name;

  /// Whether a search matches the title: its name, the original title,
  /// year, director, cast or genres.
  static bool matches(TitleGroup g, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    final m = g.meta;
    final hay = [
      g.displayTitle,
      g.lead.title,
      m.originalTitle,
      if (m.year != null) '${m.year}',
      m.director,
      m.cast,
      m.genres,
      g.lead.set?.name,
    ].whereType<String>().join('\n').toLowerCase();
    return q.split(RegExp(r'\s+')).every(hay.contains);
  }

  bool keeps(TitleGroup g) {
    final m = g.meta;
    if (watch == WatchFilter.watched && !g.watched) return false;
    if (watch == WatchFilter.unwatched && g.watched) return false;
    if (format == FormatFilter.dvd && !g.discs.any((d) => !d.kind.isBluray && d.kind != DiscKind.vcd && d.kind != DiscKind.hddvd)) return false;
    if (format == FormatFilter.hddvd && !g.discs.any((d) => d.kind == DiscKind.hddvd)) return false;
    if (format == FormatFilter.vcd && !g.discs.any((d) => d.kind == DiscKind.vcd)) return false;
    if (format == FormatFilter.bluray && !g.discs.any((d) => d.kind.isBluray)) return false;
    if (type == TypeFilter.films && g.tv) return false;
    if (type == TypeFilter.series && !g.tv) return false;
    if (missingInfo && m.known) return false;
    return true;
  }

  /// What [title] is filed under: without a leading "The", "A" or "An", and
  /// without the quotes or dots some titles start with.
  static String sortName(String title) {
    final t = title.toLowerCase().trim().replaceFirst(RegExp(r'''^['"\u2018\u2019\u201C\u201D.\u2026\u00BF\u00A1(\[]+(?=.)'''), '');
    final short = t.replaceFirst(RegExp(r'^(the|an|a)\s+(?=\S)'), '');
    return short.isEmpty ? title.toLowerCase() : short;
  }

  /// [titles] filtered by this view and [query], sorted.
  List<TitleGroup> apply(Iterable<TitleGroup> titles, String query) {
    final v = titles.where((g) => keeps(g) && matches(g, query)).toList();
    int byName(TitleGroup a, TitleGroup b) {
      final t = sortName(a.displayTitle).compareTo(sortName(b.displayTitle));
      if (t != 0) return t;
      final whole = a.displayTitle.toLowerCase().compareTo(b.displayTitle.toLowerCase());
      return whole != 0 ? whole : a.key.compareTo(b.key);
    }

    // Titles missing the sorted-by value go last, whichever the direction.
    int byValue<T extends Comparable<dynamic>>(TitleGroup a, TitleGroup b, T? Function(TitleGroup) f) {
      final x = f(a), y = f(b);
      if (x == null && y == null) return byName(a, b);
      if (x == null) return 1;
      if (y == null) return -1;
      final c = descending ? y.compareTo(x) : x.compareTo(y);
      return c != 0 ? c : byName(a, b);
    }

    v.sort(switch (sortBy) {
      SortBy.name => (a, b) => descending ? byName(b, a) : byName(a, b),
      SortBy.added => (a, b) => byValue<DateTime>(a, b, (g) => g.added),
      SortBy.released => (a, b) => byValue<String>(a, b, (g) => _releaseKey(g.meta)),
      SortBy.runtime => (a, b) => byValue<num>(a, b, (g) => g.meta.runtime),
      SortBy.rating => (a, b) => byValue<num>(a, b, (g) => double.tryParse(g.meta.rating ?? '')),
    });
    return v;
  }

  static String? _releaseKey(DiscMeta m) => m.release ?? (m.year == null ? null : '${m.year}-99');

  static const _k = 'shelf.view';

  static Future<ShelfView> load() async {
    final s = (await SharedPreferences.getInstance()).getString(_k);
    if (s == null) return const ShelfView();
    final f = {for (final kv in s.split(';')) if (kv.contains('=')) kv.split('=')[0]: kv.split('=')[1]};
    T pick<T extends Enum>(List<T> values, String? name, T fallback) =>
        values.where((v) => v.name == name).firstOrNull ?? fallback;
    return ShelfView(
      sortBy: pick(SortBy.values, f['sort'], SortBy.name),
      descending: f['desc'] == '1',
      watch: pick(WatchFilter.values, f['watch'], WatchFilter.all),
      format: pick(FormatFilter.values, f['format'], FormatFilter.all),
      type: pick(TypeFilter.values, f['type'], TypeFilter.all),
      missingInfo: f['missing'] == '1',
    );
  }

  Future<void> save() async => (await SharedPreferences.getInstance()).setString(_k,
      'sort=${sortBy.name};desc=${descending ? 1 : 0};watch=${watch.name};format=${format.name};'
      'type=${type.name};missing=${missingInfo ? 1 : 0}');
}

/// Pick how the shelf is sorted and filtered. Changes apply as they're made.
Future<void> showSortFilter(BuildContext context,
    {required ShelfView view, required ValueChanged<ShelfView> onChanged, bool tv = false, bool sheet = false}) {
  final panel = _SortFilterPanel(initial: view, onChanged: onChanged, tv: tv);
  if (sheet) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => SafeArea(child: panel),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (_) => Dialog(
      alignment: tv ? Alignment.center : Alignment.topRight,
      insetPadding: tv ? const EdgeInsets.all(48) : const EdgeInsets.fromLTRB(24, 64, 16, 24),
      child: ConstrainedBox(constraints: BoxConstraints(maxWidth: tv ? 720 : 440, maxHeight: 640), child: panel),
    ),
  );
}

class _SortFilterPanel extends StatefulWidget {
  const _SortFilterPanel({required this.initial, required this.onChanged, required this.tv});
  final ShelfView initial;
  final ValueChanged<ShelfView> onChanged;
  final bool tv;

  @override
  State<_SortFilterPanel> createState() => _SortFilterPanelState();
}

class _SortFilterPanelState extends State<_SortFilterPanel> {
  late ShelfView v = widget.initial;

  void _set(ShelfView n) {
    setState(() => v = n);
    widget.onChanged(n);
    n.save();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    Widget heading(String s) => Padding(
          padding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
          child: Text(s.toUpperCase(),
              style: t.textTheme.labelSmall?.copyWith(letterSpacing: 1.2, color: t.colorScheme.onSurfaceVariant)),
        );
    Widget choices<T>(List<(T, String)> items, T selected, ValueChanged<T> pick) => Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (value, label) in items)
              ChoiceChip(label: Text(label), selected: value == selected, onSelected: (_) => pick(value)),
          ],
        );
    final directions = switch (v.sortBy) {
      SortBy.name => ('A to Z', 'Z to A'),
      SortBy.added || SortBy.released => ('Oldest first', 'Newest first'),
      SortBy.runtime => ('Shortest first', 'Longest first'),
      SortBy.rating => ('Lowest first', 'Highest first'),
    };
    return Padding(
      padding: EdgeInsets.all(widget.tv ? 28 : 20),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text('Sort and filter', style: t.textTheme.titleLarge)),
          if (v.filters > 0 || v.sortBy != SortBy.name || v.descending)
            TextButton(onPressed: () => _set(const ShelfView()), child: const Text('Reset')),
          IconButton(tooltip: 'Close', icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
        ]),
        Flexible(
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              heading('Sort by'),
              choices([for (final s in SortBy.values) (s, s.label)], v.sortBy,
                  (s) => _set(v.copyWith(sortBy: s, descending: ShelfView.defaultDescending(s)))),
              const SizedBox(height: 10),
              choices([(false, directions.$1), (true, directions.$2)], v.descending,
                  (d) => _set(v.copyWith(descending: d))),
              heading('Watched'),
              choices([(WatchFilter.all, 'All'), (WatchFilter.unwatched, 'Not watched'), (WatchFilter.watched, 'Watched')],
                  v.watch, (w) => _set(v.copyWith(watch: w))),
              heading('Format'),
              choices([(FormatFilter.all, 'All'), (FormatFilter.dvd, 'DVD'), (FormatFilter.bluray, 'Blu-ray'), (FormatFilter.hddvd, 'HD DVD'), (FormatFilter.vcd, 'VCD')], v.format,
                  (f) => _set(v.copyWith(format: f))),
              heading('Type'),
              choices([(TypeFilter.all, 'All'), (TypeFilter.films, 'Films'), (TypeFilter.series, 'TV series')], v.type,
                  (x) => _set(v.copyWith(type: x))),
              heading('Film information'),
              choices([(false, 'All'), (true, 'Missing only')], v.missingInfo,
                  (x) => _set(v.copyWith(missingInfo: x))),
            ]),
          ),
        ),
      ]),
    );
  }
}
