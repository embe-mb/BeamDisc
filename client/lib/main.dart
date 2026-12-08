import 'dart:io' show File, Platform;

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'api.dart';
import 'input/gamepad.dart';
import 'licenses.dart';
import 'screens/connect.dart';
import 'screens/shelf.dart';
import 'screens/sign_in.dart';
import 'settings.dart';
import 'window.dart';

const libmpvOverride = String.fromEnvironment('BEAMDISC_LIBMPV');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(libmpv: libmpvOverride.isEmpty ? _bundledLibmpv() : libmpvOverride);
  // Developer aid: BEAMDISC_SERVER (and BEAMDISC_TOKEN, a session token)
  // pick the server for this run, ahead of the saved one (left as it is).
  final env = Platform.environment;
  final dev = env['BEAMDISC_SERVER'];
  final saved = dev != null && dev.isNotEmpty ? SavedServer(dev, env['BEAMDISC_TOKEN']) : await SavedServer.load();
  registerNativeLicenses();
  runApp(BeamDiscApp(saved: saved));
  WindowsGamepad.start();
  AppWindow.applySetting();
}

/// On Linux, the patched libmpv that ships in the bundle's lib folder,
/// rather than whatever libmpv the system has.
String? _bundledLibmpv() {
  if (!Platform.isLinux) return null;
  final f = File('${File(Platform.resolvedExecutable).parent.path}/lib/libmpv.so.2');
  return f.existsSync() ? f.path : null;
}

class BeamDiscApp extends StatelessWidget {
  const BeamDiscApp({super.key, this.saved});
  final SavedServer? saved;

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF3D7BFF),
      brightness: Brightness.dark,
    );
    return MaterialApp(
      title: 'BeamDisc',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: const Color(0xFF0E1014),
        useMaterial3: true,
        // Big, clear focus rings: the app is also driven by TV remotes.
        focusColor: scheme.primary.withValues(alpha: 0.35),
        // Pages fade into each other on every platform.
        pageTransitionsTheme: PageTransitionsTheme(builders: {
          for (final p in TargetPlatform.values) p: const FadePageTransitions(),
        }),
      ),
      home: switch (saved) {
        null => const ConnectScreen(),
        SavedServer(token: null || '') => ReconnectScreen(address: saved!.address),
        final s => ShelfScreen(api: BeamDiscApi(BeamDiscApi.parseAddress(s.address), s.token)),
      },
    );
  }
}

/// A plain cross-fade between pages: the new page fades in over the old one
/// (and out again on the way back), with nothing drawn in between.
class FadePageTransitions extends PageTransitionsBuilder {
  const FadePageTransitions();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 260);

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    return FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut, reverseCurve: Curves.easeIn),
      child: child,
    );
  }
}
