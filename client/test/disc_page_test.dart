import 'dart:async';

import 'package:beamdisc/api.dart';
import 'package:beamdisc/screens/disc_page.dart';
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

void main() {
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
    await tester.pumpWidget(MaterialApp(home: DiscPage(api: _SilentApi(), disc: disc)));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Some Film'), findsWidgets);
  });
}
