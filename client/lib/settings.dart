import 'dart:io' show Platform;

import 'package:shared_preferences/shared_preferences.dart';

import 'dev_env.dart';
import 'ui_scale.dart';

/// The server this client talks to, remembered between launches.
class SavedServer {
  SavedServer(this.address, this.token);
  final String address;
  final String? token;

  static const _kAddress = 'server.address';
  static const _kToken = 'server.token';

  static Future<SavedServer?> load() async {
    final p = await SharedPreferences.getInstance();
    final a = p.getString(_kAddress);
    return a == null ? null : SavedServer(a, p.getString(_kToken));
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kAddress, address);
    if (token == null || token!.isEmpty) {
      await p.remove(_kToken);
    } else {
      await p.setString(_kToken, token!);
    }
  }

  static Future<void> forget() async {
    final p = await SharedPreferences.getInstance();
    await p.remove(_kAddress);
    await p.remove(_kToken);
  }
}

/// Where a DVD starts (a developer aid; Authentic Play is the whole disc).
enum DvdStart {
  /// Everything the disc plays first: warnings, trailers, intros.
  wholeDisc,

  /// Skip ahead to the disc's menu.
  menu,
}

class PlaybackPrefs {
  static const _kClosedCaptions = 'playback.closedCaptions';

  /// List the closed captions MPEG-2 video carries among the subtitles.
  static Future<bool> closedCaptions() async =>
      (await SharedPreferences.getInstance()).getBool(_kClosedCaptions) ?? false;

  static Future<void> setClosedCaptions(bool v) async =>
      (await SharedPreferences.getInstance()).setBool(_kClosedCaptions, v);

}

/// Which player interface to use.
enum UiMode {
  /// Mobile on phones and tablets, Desktop on computers.
  auto,

  /// Touch: big buttons, double-tap to skip 10 s.
  mobile,

  /// Mouse and keyboard: a classic player bar, fullscreen.
  desktop,

  /// Remote or gamepad: a timeline on Up and a side menu on OK.
  tv,
}

class InterfacePrefs {
  static const _kMode = 'interface.mode';

  static Future<UiMode> mode() async {
    final p = await SharedPreferences.getInstance();
    return UiMode.values.where((m) => m.name == p.getString(_kMode)).firstOrNull ?? UiMode.auto;
  }

  static Future<void> setMode(UiMode m) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kMode, m.name);
  }

  static const _kTitles = 'interface.titlesUnderPosters';

  /// Show each title's name and format under its poster, in place of the
  /// format banner across the top. Developer aid: BEAMDISC_TITLES=0|1
  /// overrides it.
  static Future<bool> titlesUnderPosters() async {
    final env = devEnv['BEAMDISC_TITLES'];
    if (env == '0' || env == '1') return env == '1';
    return (await SharedPreferences.getInstance()).getBool(_kTitles) ?? false;
  }

  static Future<void> setTitlesUnderPosters(bool v) async =>
      (await SharedPreferences.getInstance()).setBool(_kTitles, v);

  static const _kSize = 'interface.size';

  /// Interface size for Desktop and TV: 0 sizes it to the display, else a
  /// percentage (see ui_scale.dart). Developer aid: BEAMDISC_UI_SIZE (a
  /// percentage) overrides it.
  static Future<int> size() async {
    final env = int.tryParse(devEnv['BEAMDISC_UI_SIZE'] ?? '');
    if (env != null && env >= 50 && env <= 300) return env;
    return (await SharedPreferences.getInstance()).getInt(_kSize) ?? 0;
  }

  static Future<void> setSize(int percent) async {
    final p = await SharedPreferences.getInstance();
    await p.setInt(_kSize, percent);
    UiScale.size.value = percent;
  }

  /// The interface to show now: the setting, with Automatic worked out
  /// (Mobile on phones and tablets, Desktop on computers). Developer aid:
  /// BEAMDISC_UI=tv|desktop|mobile overrides it.
  static Future<UiMode> effective() async {
    final env = UiMode.values.where((m) => m.name == devEnv['BEAMDISC_UI']).firstOrNull;
    final m = env ?? await mode();
    final phone = Platform.isAndroid || Platform.isIOS;
    // Phones, tablets and TV boxes have no Desktop layout.
    final ui = m == UiMode.tv || (m != UiMode.auto && !phone) ? m : (phone ? UiMode.mobile : UiMode.desktop);
    UiScale.mode.value = ui;
    UiScale.size.value = await size();
    return ui;
  }
}

/// Deinterlacing: mpv's deinterlace option.
enum Deinterlace {
  /// Only frames the disc marks as interlaced (most DVDs of TV material,
  /// some film DVDs, 1080i Blu-rays).
  auto,

  /// Every frame: for discs whose interlaced video isn't marked as such.
  always,

  /// Never.
  off,
}

class VideoPrefs {
  static const _kDeinterlace = 'video.deinterlace';

  static Future<Deinterlace> deinterlace() async {
    final p = await SharedPreferences.getInstance();
    return Deinterlace.values.where((m) => m.name == p.getString(_kDeinterlace)).firstOrNull ?? Deinterlace.auto;
  }

  static Future<void> setDeinterlace(Deinterlace d) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kDeinterlace, d.name);
  }

  // A new key: the old one ('video.matchRefresh') was on by default, and
  // switching the screen's rate is now something to opt into.
  static const _kMatchRefresh = 'video.switchRefresh';
  static const _kSmooth = 'video.smoothMotion';

  /// Switch the screen's refresh rate to suit the disc while it plays
  /// (refresh_match.dart). Windows and Android TV; off unless chosen (the
  /// screen goes black for a moment at each switch). Phones switch without
  /// asking (android_video.dart). Developer aid:
  /// BEAMDISC_MATCH_REFRESH=0|1 overrides it.
  static Future<bool> matchRefresh() async {
    final env = devEnv['BEAMDISC_MATCH_REFRESH'];
    if (env == '0' || env == '1') return env == '1';
    return (await SharedPreferences.getInstance()).getBool(_kMatchRefresh) ?? false;
  }

  /// Pace the picture to the screen's own refresh, blending the two frames
  /// at a frame change where a frame would otherwise be held for an uneven
  /// number of refreshes (a 29.97 fps DVD on a 75 Hz screen). Developer aid:
  /// BEAMDISC_SMOOTH=0|1 overrides it.
  static Future<bool> smoothMotion() async {
    final env = devEnv['BEAMDISC_SMOOTH'];
    if (env == '0' || env == '1') return env == '1';
    return (await SharedPreferences.getInstance()).getBool(_kSmooth) ?? true;
  }

  static Future<void> setSmoothMotion(bool on) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kSmooth, on);
  }

  static Future<void> setMatchRefresh(bool on) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kMatchRefresh, on);
  }

  static const _kHdr = 'video.hdr';

  /// Show HDR films in HDR where the screen is in HDR (Windows). Developer
  /// aid: BEAMDISC_HDR=0 never does, =force also draws that way on a screen
  /// that isn't.
  static Future<bool> hdr() async {
    final env = devEnv['BEAMDISC_HDR'];
    if (env == '0' || env == 'force') return env != '0';
    return (await SharedPreferences.getInstance()).getBool(_kHdr) ?? true;
  }

  static bool get hdrForced => devEnv['BEAMDISC_HDR'] == 'force';

  static Future<void> setHdr(bool on) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kHdr, on);
  }

  /// The value for mpv's deinterlace option.
  static String mpvValue(Deinterlace d) => switch (d) {
        Deinterlace.auto => 'auto',
        Deinterlace.always => 'yes',
        Deinterlace.off => 'no',
      };
}

/// Film metadata from TMDB.
class MetadataPrefs {
  static const _kKey = 'metadata.tmdbKey';
  static const _kFanart = 'metadata.fanartKey';
  static const _kAuto = 'metadata.autoMatch';
  static const _kDiscDb = 'metadata.discDb';

  /// The user's own TMDB key, if they entered one (else the built-in one).
  static Future<String> tmdbKey() async => (await SharedPreferences.getInstance()).getString(_kKey) ?? '';

  static Future<void> setTmdbKey(String v) async {
    final p = await SharedPreferences.getInstance();
    v.trim().isEmpty ? await p.remove(_kKey) : await p.setString(_kKey, v.trim());
  }

  /// The user's own fanart.tv key, for disc art.
  static Future<String> fanartKey() async => (await SharedPreferences.getInstance()).getString(_kFanart) ?? '';

  static Future<void> setFanartKey(String v) async {
    final p = await SharedPreferences.getInstance();
    v.trim().isEmpty ? await p.remove(_kFanart) : await p.setString(_kFanart, v.trim());
  }

  /// Look new discs up on TMDB by their names.
  static Future<bool> autoMatch() async => (await SharedPreferences.getInstance()).getBool(_kAuto) ?? true;

  static Future<void> setAutoMatch(bool v) async => (await SharedPreferences.getInstance()).setBool(_kAuto, v);

  /// Look discs up on TheDiscDB for the names of their extras and tracks.
  static Future<bool> discDb() async => (await SharedPreferences.getInstance()).getBool(_kDiscDb) ?? false;

  static Future<void> setDiscDb(bool v) async => (await SharedPreferences.getInstance()).setBool(_kDiscDb, v);
}

/// The text colour image subtitles (DVD and Blu-ray) are drawn in.
enum SubColor {
  /// The colours the disc sets.
  disc('As on the disc', null),
  white('White', 0xFFFFFFFF),
  yellow('Yellow', 0xFFFFE14D),
  grey('Light grey', 0xFFD0D0D0),
  cyan('Cyan', 0xFF6FE3FF);

  const SubColor(this.label, this.argb);
  final String label;
  final int? argb;

  /// For mpv's sub-image-color option (#AARRGGBB), or null to leave it off.
  String? get mpv => argb == null ? null : '#${argb!.toRadixString(16).padLeft(8, '0').toUpperCase()}';
}

/// How subtitles look during the film. Menus always keep the disc's own
/// look, so their buttons line up and keep their colours.
class SubtitlePrefs {
  static const _kColor = 'subs.color';
  static const _kScale = 'subs.scale';
  static const _kPosition = 'subs.position';

  static Future<SubColor> color() async {
    final p = await SharedPreferences.getInstance();
    return SubColor.values.where((c) => c.name == p.getString(_kColor)).firstOrNull ?? SubColor.disc;
  }

  static Future<void> setColor(SubColor c) async => (await SharedPreferences.getInstance()).setString(_kColor, c.name);

  /// Size, 1.0 = as on the disc.
  static Future<double> scale() async =>
      ((await SharedPreferences.getInstance()).getDouble(_kScale) ?? 1.0).clamp(0.5, 2.0);

  static Future<void> setScale(double v) async =>
      (await SharedPreferences.getInstance()).setDouble(_kScale, v.clamp(0.5, 2.0));

  /// How far up the picture they sit, 0 = where the disc puts them.
  static Future<int> raise() async =>
      ((await SharedPreferences.getInstance()).getInt(_kPosition) ?? 0).clamp(0, 25);

  static Future<void> setRaise(int v) async =>
      (await SharedPreferences.getInstance()).setInt(_kPosition, v.clamp(0, 25));
}

/// How a 3D Blu-ray is shown. What a 3D screen needs depends on the screen.
enum Stereo3d {
  off('no', '2D', 'The picture for one eye, on any screen'),
  sideBySide('sbs', 'Side by side', 'For 3D TVs and projectors: choose the same in the 3D menu of the TV'),
  topBottom('tab', 'Top and bottom', 'The same, for a screen that takes this instead. Sharper on some of them'),
  sideBySideFull('sbs-full', 'Side by side, full width', 'Both pictures in full, for headsets and glasses that take a double-wide picture'),
  redCyan('red-cyan', 'Red and cyan glasses', 'For any screen, with paper glasses. The colours suffer');

  const Stereo3d(this.mpv, this.label, this.note);

  /// The player's own name for it.
  final String mpv;
  final String label;
  final String note;

  /// Where a point of the whole picture (0..1) is in the eye's picture it's on.
  (double, double) onEye(double x, double y) => switch (this) {
        sideBySide || sideBySideFull => (x < 0.5 ? x * 2 : x * 2 - 1, y),
        topBottom => (x, y < 0.5 ? y * 2 : y * 2 - 1),
        _ => (x, y),
      };

  static Stereo3d from(String? v) => values.firstWhere((m) => m.mpv == v, orElse: () => off);
}

/// Smaller playback preferences.
class PlayerPrefs {
  static const _k3d = 'player.stereo3d';
  static const _k3dSwap = 'player.stereo3dSwap';

  /// How 3D Blu-rays start. The player changes it too: it goes with the screen.
  static Future<Stereo3d> stereo3d() async =>
      Stereo3d.from(devEnv['BEAMDISC_3D'] ?? (await SharedPreferences.getInstance()).getString(_k3d));
  static Future<void> setStereo3d(Stereo3d v) async => (await SharedPreferences.getInstance()).setString(_k3d, v.mpv);

  /// Give each eye the other's picture, for a screen that has them the wrong
  /// way round.
  static Future<bool> swapEyes() async => (await SharedPreferences.getInstance()).getBool(_k3dSwap) ?? false;
  static Future<void> setSwapEyes(bool v) async => (await SharedPreferences.getInstance()).setBool(_k3dSwap, v);

  static const _kSkip = 'player.skipButton';
  static const _kRemember = 'player.rememberVolume';
  static const _kVolume = 'player.volume';

  /// Offer the Skip button during warnings, trailers and logos. Developer
  /// aid: BEAMDISC_SKIP_BUTTON=0|1 overrides it.
  static Future<bool> skipButton() async {
    final env = devEnv['BEAMDISC_SKIP_BUTTON'];
    if (env == '0' || env == '1') return env == '1';
    return (await SharedPreferences.getInstance()).getBool(_kSkip) ?? true;
  }

  static Future<void> setSkipButton(bool v) async => (await SharedPreferences.getInstance()).setBool(_kSkip, v);

  static const _kPip = 'player.offerPip';

  /// Point out where a film has picture-in-picture to see. Off unless asked
  /// for: a disc has its own sign for it, and the controls have a button.
  static Future<bool> pipNotice() async => (await SharedPreferences.getInstance()).getBool(_kPip) ?? false;

  static Future<void> setPipNotice(bool v) async => (await SharedPreferences.getInstance()).setBool(_kPip, v);

  /// Start each film at the volume the last one ended at (computers only:
  /// Android's own volume is used there).
  static Future<bool> rememberVolume() async => (await SharedPreferences.getInstance()).getBool(_kRemember) ?? true;

  static Future<void> setRememberVolume(bool v) async =>
      (await SharedPreferences.getInstance()).setBool(_kRemember, v);

  static Future<double> volume() async =>
      ((await SharedPreferences.getInstance()).getDouble(_kVolume) ?? 100).clamp(0, 100);

  static Future<void> setVolume(double v) async =>
      (await SharedPreferences.getInstance()).setDouble(_kVolume, v.clamp(0, 100));
}

/// What the viewer steers BeamDisc with. Chooses which button guide the
/// Navigation setting shows.
enum NavDevice {
  gamepad('Gamepad', 'A twin-stick controller'),
  remote('Remote', 'A TV or streaming-box remote: arrows, OK and Back'),
  keyboardMouse('Keyboard and mouse', 'Keys for the player, the mouse for disc menus');

  const NavDevice(this.label, this.description);
  final String label;
  final String description;
}

class NavigationPrefs {
  static const _kDevice = 'navigation.device';

  /// The saved choice; until one is made, a remote on phones, tablets and
  /// TV boxes, a keyboard and mouse on computers.
  static Future<NavDevice> device() async {
    final p = await SharedPreferences.getInstance();
    final saved = NavDevice.values.where((d) => d.name == p.getString(_kDevice)).firstOrNull;
    if (saved != null) return saved;
    return Platform.isAndroid || Platform.isIOS ? NavDevice.remote : NavDevice.keyboardMouse;
  }

  static Future<void> setDevice(NavDevice d) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kDevice, d.name);
  }
}

/// On computers: the app fills the screen, or sits in a window.
class WindowPrefs {
  static const _kFull = 'window.fullscreen';

  /// Developer aid: BEAMDISC_FULLSCREEN=0|1 overrides it.
  static Future<bool> fullScreen() async {
    final env = devEnv['BEAMDISC_FULLSCREEN'];
    if (env == '0' || env == '1') return env == '1';
    return (await SharedPreferences.getInstance()).getBool(_kFull) ?? false;
  }

  static Future<void> setFullScreen(bool on) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kFull, on);
  }
}

/// A language a disc can be told, with the codes DVD and Blu-ray use.
enum DiscLanguage {
  english('English', 'en', 'eng'),
  arabic('Arabic', 'ar', 'ara'),
  chinese('Chinese', 'zh', 'zho'),
  czech('Czech', 'cs', 'ces'),
  danish('Danish', 'da', 'dan'),
  dutch('Dutch', 'nl', 'nld'),
  finnish('Finnish', 'fi', 'fin'),
  french('French', 'fr', 'fra'),
  german('German', 'de', 'deu'),
  greek('Greek', 'el', 'ell'),
  hebrew('Hebrew', 'he', 'heb'),
  hindi('Hindi', 'hi', 'hin'),
  hungarian('Hungarian', 'hu', 'hun'),
  italian('Italian', 'it', 'ita'),
  japanese('Japanese', 'ja', 'jpn'),
  korean('Korean', 'ko', 'kor'),
  norwegian('Norwegian', 'no', 'nor'),
  polish('Polish', 'pl', 'pol'),
  portuguese('Portuguese', 'pt', 'por'),
  russian('Russian', 'ru', 'rus'),
  spanish('Spanish', 'es', 'spa'),
  swedish('Swedish', 'sv', 'swe'),
  thai('Thai', 'th', 'tha'),
  turkish('Turkish', 'tr', 'tur');

  const DiscLanguage(this.label, this.dvd, this.bluray);
  final String label, dvd, bluray;

  static DiscLanguage of(String? code) => values.firstWhere((l) => l.dvd == code, orElse: () => english);
}

/// The languages a disc is told when it asks its player. Discs made for
/// several countries start the matching menus, sound and subtitles.
class LanguagePrefs {
  static Future<DiscLanguage> _get(String k) async =>
      DiscLanguage.of((await SharedPreferences.getInstance()).getString('language.$k'));
  static Future<void> _put(String k, DiscLanguage l) async =>
      (await SharedPreferences.getInstance()).setString('language.$k', l.dvd);

  static Future<DiscLanguage> menus() => _get('menus');
  static Future<DiscLanguage> audio() => _get('audio');
  static Future<DiscLanguage> subtitles() => _get('subtitles');
  static Future<void> setMenus(DiscLanguage l) => _put('menus', l);
  static Future<void> setAudio(DiscLanguage l) => _put('audio', l);
  static Future<void> setSubtitles(DiscLanguage l) => _put('subtitles', l);
}
