import 'package:beamdisc/api.dart';
import 'package:beamdisc/disc_structure.dart';
import 'package:beamdisc/screens/shelf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A server with one Video CD.
class _Api extends BeamDiscApi {
  _Api(this.menu) : super(Uri.parse('http://127.0.0.1:1/'), null);
  final String menu;

  @override
  Future<Account> me() async => account = Account.fromJson({'id': 'a', 'name': 'a', 'role': 'user', 'admin': false});
  @override
  Future<List<Library>> libraries() async => [Library(0, 'Films', 1)];
  @override
  Future<List<Disc>> discs() async => [
        Disc.fromJson({
          'id': 'v', 'title': 'A Video CD', 'library': 0, 'path': 'A Video CD/x.cue', 'source': 'iso', 'kind': 'vcd',
          'size': 1, 'added': 0, 'image': 'i', 'set': null, 'meta': <String, dynamic>{},
        }),
      ];
  @override
  Future<DiscStructure?> structure(Disc d) async => DiscStructure.fromJson({
        'kind': 'vcd', 'menu': false, 'top_menu': menu, 'main_title': 1, 'titles': const [],
      });
}

void main() {
  testWidgets('a long press offers a Video CD\'s menus only when it has them', (t) async {
    SharedPreferences.setMockInitialValues({'interface.mode': 'tv'});
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final (menu, authentic) in [('pbc', true), ('', false)]) {
      await t.pumpWidget(MaterialApp(home: ShelfScreen(key: UniqueKey(), api: _Api(menu))));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await t.longPress(find.text('A Video CD').first);
      await t.pump(const Duration(seconds: 1));
      expect(find.text('Authentic Play'), authentic ? findsOneWidget : findsNothing);
      expect(find.text(authentic ? 'Fast Play' : 'Play'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    }
  });
}
