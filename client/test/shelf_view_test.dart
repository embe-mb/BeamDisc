import 'package:beamdisc/api.dart';
import 'package:beamdisc/shelf_view.dart';
import 'package:beamdisc/titles.dart';
import 'package:flutter_test/flutter_test.dart';

Disc disc(String id, String title, {Map<String, dynamic> meta = const {}, String kind = 'dvd-video', int added = 0}) =>
    Disc.fromJson({
      'id': id, 'title': title, 'library': 0, 'path': '$title/x.iso', 'source': 'iso', 'kind': kind,
      'size': 1, 'added': added, 'image': 'i', 'set': null, 'meta': meta,
    });

void main() {
  final a = disc('a', 'Alpha', added: 30, meta: {'source': 'tmdb', 'year': 1999, 'runtime': 120, 'rating': '6.5', 'watched': true});
  final b = disc('b', 'Bravo', added: 10, kind: 'bluray', meta: {'source': 'tmdb', 'year': 2005, 'runtime': 90, 'rating': '8.1',
      'director': 'Jane Doe', 'genres': 'Comedy'});
  final c = disc('c', 'Charlie', added: 20);
  final all = groupTitles([c, b, a]);
  List<String> ids(List<TitleGroup> l) => [for (final g in l) g.lead.id];

  test('sorts by name both ways', () {
    expect(ids(const ShelfView().apply(all, '')), ['a', 'b', 'c']);
    expect(ids(const ShelfView(descending: true).apply(all, '')), ['c', 'b', 'a']);
  });

  test('sorts by date added, release, runtime and rating; unknown values last', () {
    expect(ids(const ShelfView(sortBy: SortBy.added, descending: true).apply(all, '')), ['a', 'c', 'b']);
    expect(ids(const ShelfView(sortBy: SortBy.released, descending: true).apply(all, '')), ['b', 'a', 'c']);
    expect(ids(const ShelfView(sortBy: SortBy.released).apply(all, '')), ['a', 'b', 'c']);
    expect(ids(const ShelfView(sortBy: SortBy.runtime, descending: true).apply(all, '')), ['a', 'b', 'c']);
    expect(ids(const ShelfView(sortBy: SortBy.rating, descending: true).apply(all, '')), ['b', 'a', 'c']);
  });

  test('filters', () {
    expect(ids(const ShelfView(watch: WatchFilter.unwatched).apply(all, '')), ['b', 'c']);
    expect(ids(const ShelfView(format: FormatFilter.bluray).apply(all, '')), ['b']);
    expect(ids(const ShelfView(missingInfo: true).apply(all, '')), ['c']);
    expect(const ShelfView(format: FormatFilter.dvd, missingInfo: true).filters, 2);
  });

  test('search looks at titles, years, people and genres', () {
    expect(ids(const ShelfView().apply(all, 'jane')), ['b']);
    expect(ids(const ShelfView().apply(all, '1999')), ['a']);
    expect(ids(const ShelfView().apply(all, 'comedy bravo')), ['b']);
    expect(ids(const ShelfView().apply(all, 'nothing')), isEmpty);
  });
}
