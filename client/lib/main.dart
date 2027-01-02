import 'dart:ui' show PlatformDispatcher;
import 'dart:io' show File, FileMode, Platform;

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'api.dart';
import 'dev_env.dart';
import 'input/arrow_focus.dart';
import 'input/focus_glow.dart';
import 'input/gamepad.dart';
import 'licenses.dart';
import 'screens/connect.dart';
import 'screens/shelf.dart';
import 'screens/sign_in.dart';
import 'settings.dart';
import 'ui_scale.dart';
import 'window.dart';

const libmpvOverride = String.fromEnvironment('BEAMDISC_LIBMPV');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(libmpv: libmpvOverride.isEmpty ? _bundledLibmpv() : libmpvOverride);
  // Developer aid: BEAMDISC_SERVER (and BEAMDISC_TOKEN, a session token)
  // pick the server for this run, ahead of the saved one (left as it is).
  final env = devEnv;
  final dev = env['BEAMDISC_SERVER'];
  final saved = dev != null && dev.isNotEmpty ? SavedServer(dev, env['BEAMDISC_TOKEN']) : await SavedServer.load();
  // Developer aid: BEAMDISC_ERROR_LOG=<file> appends every error drawing
  // the interface there.
  final errorLog = env['BEAMDISC_ERROR_LOG'];
  // Errors in the app go to the server's log (Dashboard) too.
  FlutterError.onError = (e) {
    if (errorLog != null && errorLog.isNotEmpty) {
      File(errorLog).writeAsStringSync('${e.exceptionAsString()}\n${e.stack}\n\n', mode: FileMode.append);
    }
    _reportCrash(e.exceptionAsString(), e.stack);
    FlutterError.presentError(e);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    _reportCrash(error.toString(), stack);
    return false;
  };
  registerNativeLicenses();
  await InterfacePrefs.effective(); // sets the interface's size
  runApp(BeamDiscApp(saved: saved));
  Gamepad.start();
  AppWindow.applySetting();
}

/// An error in the app, for the server's log: what went wrong and where (the
/// first frame of the app's own code), without file paths.
void _reportCrash(String what, StackTrace? stack) {
  final where = stack
      ?.toString()
      .split('\n')
      .firstWhere((l) => l.contains('package:beamdisc/'), orElse: () => '')
      .replaceAll(RegExp(r'^#\d+\s+'), '')
      .replaceAll(RegExp(r'\(package:beamdisc/'), '(');
  final first = what.split('\n').first;
  final os = Platform.operatingSystem;
  BeamDiscApi.current?.report('error', 'app',
      'App error ($os): $first${where == null || where.isEmpty ? '' : ' at $where'}');
}

/// On Linux, the patched libmpv that ships in the bundle's lib folder,
/// rather than whatever libmpv the system has.
String? _bundledLibmpv() {
  if (!Platform.isLinux) return null;
  final f = File('${File(Platform.resolvedExecutable).parent.path}/lib/libmpv.so.2');
  return f.existsSync() ? f.path : null;
}

bool _tvFocused(Set<WidgetState> s) =>
    s.contains(WidgetState.focused) && !s.contains(WidgetState.disabled) && UiScale.mode.value == UiMode.tv;

final _tvButton = ButtonStyle(
  backgroundColor: WidgetStateProperty.resolveWith((s) => _tvFocused(s) ? Colors.white : null),
  foregroundColor: WidgetStateProperty.resolveWith((s) => _tvFocused(s) ? Colors.black : null),
  iconColor: WidgetStateProperty.resolveWith((s) => _tvFocused(s) ? Colors.black : null),
);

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
      builder: (context, child) => PointerHider(
          child: ArrowsLeaveText(child: CenteredFocus(child: UiScale(child: FocusGlow(child: child ?? const SizedBox.shrink()))))),
      theme: ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: const Color(0xFF0E1014),
        useMaterial3: true,
        // Big, clear focus rings: the app is also driven by TV remotes.
        focusColor: scheme.primary.withValues(alpha: 0.35),
        // On a TV, the button the remote is on turns white, like the player's
        // side menu: a tint was too faint to see from across the room.
        filledButtonTheme: FilledButtonThemeData(style: _tvButton),
        textButtonTheme: TextButtonThemeData(style: _tvButton),
        outlinedButtonTheme: OutlinedButtonThemeData(style: _tvButton),
        // (A ring here: some icons have a colour of their own.)
        iconButtonTheme: IconButtonThemeData(
          style: ButtonStyle(
              side: WidgetStateProperty.resolveWith(
                  (s) => _tvFocused(s) ? const BorderSide(color: Colors.white, width: 3) : null)),
        ),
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
