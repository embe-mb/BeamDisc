import 'dart:async';

import 'package:beamdisc/api.dart';
import 'package:beamdisc/screens/disc_page.dart';
import 'package:beamdisc/titles.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A server that never answers, so the page stays as it is before its
/// disc structure arrives.
class _SilentApi extends BeamDiscApi {
  _SilentApi() : super(Uri.parse('http://127.0.0.1:1/'), null);

  @override
  Future<DiscMeta> meta(Disc d) => Completer<DiscMeta>().future;

  @override
  Future<DiscStructure?> structure(Disc d) => Completer<DiscStructure?>().future;
}

/// A server whose film information arrives later, while the page is open.
class _LateApi extends _SilentApi {
  final events = StreamController<Disc>.broadcast();
  @override
  Stream<Disc> get metaChanges => events.stream;
}

void main() {
  testWidgets('the disc page shows film information that arrives while it is open', (tester) async {
    final disc = Disc(
      id: 'd2',
      title: 'Folder Name',
      library: 1,
      path: 'Folder Name/x.iso',
      isFolder: false,
      kind: DiscKind.parse('dvd-video'),
      size: 1,
      added: DateTime(2026),
      image: 'iso',
    );
    final api = _LateApi();
    await tester.pumpWidget(MaterialApp(home: DiscPage(api: api, title: TitleGroup('k', [disc]))));
    await tester.pump();
    expect(find.text('Folder Name'), findsWidgets);
    // The lookup saves to another copy of the same disc (the shelf's).
    final other = Disc(
      id: 'd2', title: 'Folder Name', library: 1, path: 'Folder Name/x.iso', isFolder: false,
      kind: DiscKind.parse('dvd-video'), size: 1, added: DateTime(2026), image: 'iso',
    )..meta = DiscMeta.fromJson({'title': 'The Real Title', 'year': 1995, 'source': 'tmdb'});
    api.events.add(other);
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('The Real Title'), findsWidgets);
    expect(find.text('1995'), findsOneWidget);
  });

  testWidgets('the disc page builds before its structure has loaded', (tester) async {
    final disc = Disc(
      id: 'd1',
      title: 'Some Film',
      library: 1,
      path: 'Some Film.iso',
      isFolder: false,
      kind: DiscKind.parse('dvd-video'),
      size: 1,
      added: DateTime(2026),
      image: 'iso',
    );
    await tester.pumpWidget(MaterialApp(home: DiscPage(api: _SilentApi(), title: TitleGroup('k', [disc]))));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Some Film'), findsWidgets);
  });

  testWidgets('a film on two discs lists both, each with its own play buttons', (tester) async {
    Disc part(int n) => Disc(
          id: 'p$n', title: 'Long Film', library: 0, path: 'Long Film (2001)/Disc $n.iso', isFolder: false,
          kind: DiscKind.parse('dvd-video'), size: 1, added: DateTime(2026), image: 'iso',
          set: DiscSet(key: 'k', name: 'Long Film (2001)', tv: false, disc: n, label: 'Disc $n'),
        );
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: DiscPage(api: _SilentApi(), title: TitleGroup('k', [part(2), part(1)]))));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Disc 1'), findsOneWidget);
    expect(find.text('Disc 2'), findsOneWidget);
    expect(find.text('Authentic Play'), findsNWidgets(2));
    expect(find.text('Fast Play'), findsNWidgets(2));
    expect(find.text('About Disc 1'), findsOneWidget);
  });
}
