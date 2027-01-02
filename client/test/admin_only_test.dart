import 'package:beamdisc/api.dart';
import 'package:beamdisc/screens/disc_page.dart';
import 'package:beamdisc/screens/settings_screen.dart';
import 'package:beamdisc/settings.dart';
import 'package:beamdisc/titles.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Api extends BeamDiscApi {
  _Api(bool admin) : super(Uri.parse('http://127.0.0.1:1/'), null) {
    account = Account.fromJson({'id': 'a', 'name': 'a', 'admin': admin});
  }
  @override
  Future<List<Library>> libraries() async => const [];
  @override
  Future<List<Account>> users() async => const [];
  @override
  Future<DiscMeta> meta(Disc d) async => d.meta;
  @override
  Future<DiscStructure?> structure(Disc d) async =>
      DiscStructure.fromJson({'kind': 'dvd', 'titles': [{'n': 1, 'seconds': 6000, 'class': 'main'}]});
}

void main() {
  testWidgets('only admins see what the server is set to', (t) async {
    SharedPreferences.setMockInitialValues({'metadata.tmdbKey': 'secret'});
    t.view.physicalSize = const Size(1000, 9000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final admin in [true, false]) {
      for (final ui in [UiMode.desktop, UiMode.tv, UiMode.mobile]) {
        await t.pumpWidget(MaterialApp(home: SettingsScreen(key: UniqueKey(), api: _Api(admin), ui: ui)));
        await t.pumpAndSettle();
        for (final s in ['Libraries', 'Users', 'Force rescan', 'Film information', 'TMDB API key', 'fanart.tv API key',
          'Look up names on TheDiscDB', 'Server address']) {
          expect(find.text(s), admin ? findsOneWidget : findsNothing, reason: '$s, ${ui.name}, admin $admin');
        }
        for (final s in ['Interface', 'Playback', 'Picture', 'Subtitles', 'About']) {
          expect(find.text(s), findsWidgets, reason: '$s, ${ui.name}, admin $admin');
        }
      }
    }
  });

  for (final admin in [true, false]) {
    final who = admin ? 'an admin' : 'anyone else';
    final some = admin ? findsOneWidget : findsNothing;

    testWidgets("a disc's page for $who", (t) async {
      SharedPreferences.setMockInitialValues({});
      t.view.physicalSize = const Size(1200, 3000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final d = Disc(id: 'a', title: 'A', library: 0, path: 'where/it/is', isFolder: true, kind: DiscKind.dvdVideo, size: 1,
          added: DateTime(2026), image: '/i');
      await t.pumpWidget(MaterialApp(home: DiscPage(api: _Api(admin), title: TitleGroup('k', [d]))));
      await t.pump(const Duration(milliseconds: 100));
      expect(find.byTooltip('More'), some); // posters, names, details
      expect(find.text('where/it/is'), some);
      expect(find.text('Authentic Play'), findsOneWidget);
    });
  }
}
