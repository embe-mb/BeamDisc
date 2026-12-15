/// Developer aids (BEAMDISC_* settings, see where each is read) for testing
/// the real app. On computers they come from the environment. On Android an
/// app has none, so a build made with --dart-define=BEAMDISC_DEV=true reads
/// them from dev.env (KEY=VALUE lines) in the app's own folder on the
/// phone's storage, which adb can write. Ordinary builds read nothing.
library;

import 'dart:io';

const devBuild = bool.fromEnvironment('BEAMDISC_DEV');

/// The app's folder on the phone's storage, for a developer build.
const androidDevDir = '/storage/emulated/0/Android/data/app.beamdisc.beamdisc/files';

final Map<String, String> devEnv = _load();

Map<String, String> _load() {
  if (!Platform.isAndroid) return Platform.environment;
  if (!devBuild) return const {};
  try {
    final env = <String, String>{};
    for (final line in File('$androidDevDir/dev.env').readAsLinesSync()) {
      final i = line.indexOf('=');
      if (i > 0) env[line.substring(0, i).trim()] = line.substring(i + 1).trim();
    }
    return env;
  } on FileSystemException {
    return const {};
  }
}
