import 'api.dart';

/// A film or a TV show on the shelf: one case however many discs it has.
/// Its discs come from its folder in the library (the server works that out:
/// [DiscSet.key]); opening it shows them all, by season for a show.
class TitleGroup {
  TitleGroup(this.key, Iterable<Disc> discs) : discs = discs.toList()..sort(compareInSet);

  final String key;

  /// In order: by season, then disc number.
  final List<Disc> discs;

  /// The disc that stands for the whole title on the shelf: its first (for
  /// a show, the first disc of its first season). Its film information is
  /// the title's.
  Disc get lead => discs.first;
  DiscMeta get meta => lead.meta;
  String get displayTitle => lead.displayTitle;
  int get library => lead.library;
  bool get multi => discs.length > 1;

  /// A TV show (from a TV library, or matched to a series).
  bool get tv => lead.set?.tv == true || meta.isTv;

  /// The best format among its Blu-rays, if any; otherwise the first disc's.
  DiscKind get kind =>
      [DiscKind.uhd, DiscKind.bluray].where((k) => discs.any((d) => d.kind == k)).firstOrNull ?? lead.kind;

  bool get encrypted => discs.any((d) => d.encrypted);

  /// The formats it comes in (a film can be here on DVD and on Blu-ray),
  /// each with whether any of those discs is still encrypted.
  List<(DiscKind, bool)> get formats => [
        for (final k in DiscKind.values)
          if (discs.any((d) => d.kind == k)) (k, discs.any((d) => d.kind == k && d.encrypted)),
      ];

  /// Every disc watched.
  bool get watched => discs.every((d) => d.meta.watched);

  /// When the newest of its discs arrived.
  DateTime get added => discs.map((d) => d.added).reduce((a, b) => a.isAfter(b) ? a : b);

  /// The seasons it has discs for, in order (null: discs outside a season).
  List<int?> get seasons {
    final s = <int?>[];
    for (final d in discs) {
      if (!s.contains(d.set?.season)) s.add(d.set?.season);
    }
    return s;
  }

  /// The disc the user is part way through, if any.
  Disc? get resumeDisc => discs.where((d) => !d.meta.watched && d.meta.resume != null).firstOrNull;

  /// "3 SEASONS" or "2 DISCS" on the case; null for a film on one disc.
  String? get countLabel {
    final s = seasons.where((x) => x != null && x > 0).length;
    if (tv && s > 1) return '$s SEASONS';
    if (multi) return '${discs.length} DISCS';
    return null;
  }

  bool contains(String discId) => discs.any((d) => d.id == discId);
}

/// The titles [discs] make up, in no particular order. A disc the server
/// gave no title (it never should) stands alone.
List<TitleGroup> groupTitles(Iterable<Disc> discs) {
  final by = <String, List<Disc>>{};
  for (final d in discs) {
    (by[d.set?.key ?? 'disc:${d.id}'] ??= []).add(d);
  }
  return [for (final e in by.entries) TitleGroup(e.key, e.value)];
}

/// "Specials", "Season 2", or "Other discs" for discs outside a season.
String seasonName(int? season) => switch (season) {
      null => 'Other discs',
      0 => 'Specials',
      final n => 'Season $n',
    };
