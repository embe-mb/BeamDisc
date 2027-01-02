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

  test('a leading The, A or An is left out of the order', () {
    final l = groupTitles([
      disc('1', 'The Zebra'), disc('2', 'Middle'), disc('3', 'A Banana'), disc('4', 'An Apple'),
      disc('5', 'Theory'), disc('6', 'The'), disc('7', '"Cherry"'), disc('8', 'Anchor'),
    ]);
    expect(ids(const ShelfView().apply(l, '')), ['8', '4', '3', '7', '2', '6', '5', '1']);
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

  test('Video CDs are a format of their own', () {
    final v = disc('v', 'Victor', kind: 'vcd');
    expect(v.kind, DiscKind.vcd);
    final with_ = groupTitles([a, b, v]);
    expect(ids(const ShelfView(format: FormatFilter.vcd).apply(with_, '')), ['v']);
    expect(ids(const ShelfView(format: FormatFilter.dvd).apply(with_, '')), ['a']);
    expect(ids(const ShelfView(format: FormatFilter.bluray).apply(with_, '')), ['b']);
  });
}
