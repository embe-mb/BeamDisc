import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' show max;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart' show LongPressGestureRecognizer, PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../android_video.dart';
import '../api.dart';
import '../dev_env.dart';
import '../disc_loader.dart';
import '../refresh_match.dart';
import '../settings.dart';
import '../tracks.dart';
import '../widgets/chapter_timeline.dart';
import '../window.dart';

part 'player_mobile.dart';
part 'player_desktop.dart';
part 'player_tv.dart';

/// Plays one disc the way a disc player does: it starts the disc as if it
/// had just been put in, and the remote (arrow keys + Enter, a TV remote's
/// D-pad, or the mouse) drives its menus. The controls are disc controls,
/// in one of three interfaces (see [UiMode]).
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.api,
    required this.disc,
    this.dvdStart = DvdStart.wholeDisc,
    this.uiMode = UiMode.auto,
    this.fastPlay = false,
    this.resume,
  });
  final BeamDiscApi api;
  final Disc disc;

  /// For DVDs: play everything (warnings, trailers) or go to the menu.
  final DvdStart dvdStart;

  final UiMode uiMode;

  /// Skip everything the disc plays first and start the main film.
  final bool fastPlay;

  /// With [fastPlay]: start this title at this point instead (where the
  /// user stopped last time).
  final ResumePoint? resume;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}


class _Title {
  _Title(this.id, this.name);
  final int id;
  final String name;
}

/// Which TV panel is open.
enum _TvPanel { none, transport, sidebar }

class _PlayerScreenState extends State<PlayerScreen> {
  late final Player _player = Player(
    configuration: PlayerConfiguration(
      title: widget.disc.title,
      logLevel: MPVLogLevel.warn,
      // Disc images are read over the network in large blocks: give the
      // demuxer room so Blu-ray bitrates don't stall on Wi-Fi.
      bufferSize: 128 * 1024 * 1024,
    ),
  );
  late final VideoController _video = VideoController(_player);
  NativePlayer get _mpv => _player.platform as NativePlayer;

  /// The interface in use (auto resolved).
  late final UiMode _ui = switch (widget.uiMode) {
    UiMode.auto => Platform.isAndroid || Platform.isIOS ? UiMode.mobile : UiMode.desktop,
    final m => m,
  };
  bool get _isDesktopOs => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  final _keys = FocusNode(debugLabel: 'player');
  final _controlsScope = FocusScopeNode(debugLabel: 'controls');
  final List<StreamSubscription<Object?>> _subs = [];

  bool _menu = false; // the disc is in one of its menus
  // ...and that menu has buttons. A DVD can play its warnings and logos from
  // a menu section with none: to the user that is not a menu yet.
  bool _menuButtons = false;
  bool get _onMenu => _menu && _menuButtons;
  bool _menuSeen = false; // a menu with buttons, at some point since it started
  // The mouse is over one of the menu's buttons (mpv's disc-menu-pointer;
  // BD-J menus can't tell, and keep the plain arrow).
  bool _overButton = false;
  // Where the mouse last was, to ask again when a menu appears under it.
  Offset? _lastHoverPos;
  Size? _lastHoverBox;
  // The user turned subtitles off. mpv draws DVD menu highlights as
  // subtitles, so "off" (sid=no) would hide them: menus get sid=auto
  // while they're up, and "off" comes back after.
  bool _subsOff = false;
  double _subScale = 1.0;
  int _subRaise = 0;
  bool _skipEnabled = true;
  bool _rememberVolume = true;
  // What the disc holds (titles and which is the programme), from the server.
  DiscStructure? _structure;
  bool _playing = false;
  // Loading spinner: until the first picture is shown, and while playback
  // waits for the network.
  bool _voConfigured = false;
  bool _waitingForData = false;
  bool get _wantSpinner => (!_voConfigured || _waitingForData) && _fatal == null;
  // Shown only after half a second of waiting, so a DVD changing title
  // (the picture is set up again for a moment) doesn't flash it.
  bool _loading = true;
  Timer? _spinnerDelay;
  void _updateSpinner() {
    if (!_wantSpinner) {
      _spinnerDelay?.cancel();
      _spinnerDelay = null;
      if (_loading) _set(() => _loading = false);
    } else if (!_loading && _spinnerDelay == null) {
      _spinnerDelay = Timer(const Duration(milliseconds: 500), () {
        _spinnerDelay = null;
        if (_wantSpinner) _set(() => _loading = true);
      });
    }
  }

  // Playback has actually started (mpv left its idle state for the disc).
  bool _sawActive = false;
  // Decoders report recoverable problems (a DVD menu jump that cuts an audio
  // frame logs "Error decoding audio") as errors; keep the last one and
  // only show it if playback really stops.
  String? _lastError;
  double _aspect = 16 / 9;
  int _chapter = -1;
  int _chapters = 0;
  List<Duration> _chapterStarts = const [];
  int _title = -1;
  List<_Title> _titles = [];
  Duration _pos = Duration.zero;

  Timer? _statsTimer;

  final _frameTimes = <FrameTiming>[];
  void _countFrames(List<FrameTiming> t) => _frameTimes.addAll(t);

  Future<void> _printStats() async {
    const props = [
      'time-pos', 'current-edition', 'disc-menu-active', 'hwdec-current', 'video-params/w', 'video-params/h',
      'deinterlace-active', 'estimated-vf-fps', 'estimated-display-fps', 'display-fps', 'video-sync', 'avsync',
      'frame-drop-count', 'decoder-frame-drop-count', 'vo-delayed-frame-count', 'mistimed-frame-count',
      'vo-passes/fresh/count', 'demuxer-cache-duration', 'paused-for-cache', 'cache-speed', 'volume', 'sid', 'aid',
    ];
    final out = <String, String>{};
    for (final p in props) {
      try {
        out[p] = await _mpv.getProperty(p);
      } catch (_) {}
    }
    // The app's own frames over the last 2 s: how many, and the slowest
    // build and draw (ms).
    final f = List.of(_frameTimes);
    _frameTimes.clear();
    double ms(Duration d) => d.inMicroseconds / 1000;
    out['ui-frames'] = '${f.length}';
    out['ui-build-max'] = f.isEmpty ? '0' : f.map((t) => ms(t.buildDuration)).reduce(max).toStringAsFixed(1);
    out['ui-raster-max'] = f.isEmpty ? '0' : f.map((t) => ms(t.rasterDuration)).reduce(max).toStringAsFixed(1);
    final slow = f.where((t) => t.buildDuration.inMicroseconds > 6000).length;
    out['ui-slow-builds'] = '$slow';
    out['events'] = jsonEncode(_events);
    _events.clear();
    // ignore: avoid_print
    print('BDSTAT ${jsonEncode(out)}');
  }

  /// Developer aid (BEAMDISC_STATS): how often each watched mpv value
  /// changed since the last statistics line, and the time its handler took.
  final Map<String, String> _events = {};

  /// The last value each watched mpv value had.
  final Map<String, String> _seen = {};

  /// Watch an mpv value: [onChange] runs when it changes. mpv reports some
  /// values whenever they might have changed (video-params with every video
  /// frame), and handling each report rebuilt the player screen 24 to 60
  /// times a second and delayed the frames on the screen.
  Future<void> _watch(String name, Future<void> Function(String) onChange) =>
      _mpv.observeProperty(name, (v) async {
        if (_seen[name] == v) return;
        _seen[name] = v;
        final w = Stopwatch()..start();
        await onChange(v);
        if (_statsTimer == null) return;
        final old = (_events[name] ?? '0/0').split('/');
        _events[name] = '${int.parse(old[0]) + 1}/${int.parse(old[1]) + w.elapsedMicroseconds}';
      });

  /// Where the second tap of a double-tap went down (mobile layout).
  Offset? _doubleTapAt;

  /// Touch: hold on a disc menu, then slide, to move its highlight a button
  /// at a time (for menus whose buttons are too small to tap); a tap then
  /// chooses the highlighted one (player_mobile.dart).
  bool _steering = false; // finger down, steering
  bool _steered = false; // the highlight was steered: the next tap chooses
  Offset _steerLeft = Offset.zero; // movement not yet turned into a step
  Offset _lastSteer = Offset.zero; // the finger's offset at the last update

  /// Blu-ray on touch: a tap during the film opens the pop-up menu; this
  /// waits to see whether the disc has one, else shows the controls.
  Timer? _popupWait;

  /// Hold ripples on show (mobile, Android): an id and where the finger was.
  final List<(int, Offset)> _ripples = [];
  int _rippleCount = 0;

  /// The position the screen was last drawn with.
  Duration _drawnPos = Duration.zero;
  Duration _dur = Duration.zero;
  String? _fatal; // playback stopped: why
  // The tracks playing, from mpv: media_kit's own track state doesn't
  // follow a disc loaded with loadfile.
  String _aid = '';
  String _sid = '';
  // mpv's track-list, for the audio and subtitle menus (see tracks.dart).
  List<Map<String, dynamic>> _mpvTracks = const [];
  bool _showClosedCaptions = false;
  double _volume = 100;
  bool _muted = false;

  bool _controls = true;
  Timer? _hide;
  DateTime _lastMouseMove = DateTime(0);

  // Skip button (warnings, trailers): shown for 10 s when such a title
  // starts, and again when the screen is tapped.
  bool _menuCallAllowed = true;
  DateTime _skipUntil = DateTime(0);
  Timer? _skipTimer;
  int? _skipShownFor; // the title it was last shown for
  bool _skipping = false;
  // Skipped to the menu: the menu's own intro isn't something to skip.
  bool _jumpedToMenu = false;
  // Fast Play: the picture stays covered (and the sound off) until the
  // film has started.
  bool _fastPending = false;
  // Marked watched once the main film reaches its last chapter (usually
  // the end credits), or 95% of it when it has no chapters.
  bool _markedWatched = false;
  // The film of a disc with a next disc (a multi-disc film, a series) has
  // ended: offer that disc. Asked once per session.
  bool _nextAsked = false;
  bool _wasAtEnd = false; // the film reached its last chapter
  bool _handingOff = false; // replaced by the next disc's player
  // The screen's refresh rate is matched to the disc once its video is
  // known (refresh_match.dart).
  bool _refreshTried = false;
  int _videoHeight = 0;
  double _containerFps = 0;
  // Where the user is in the film, saved now and then and on leaving.
  Timer? _resumeTimer;
  ResumePoint? _lastSaved;

  // A big icon in the top left, the way a disc player answers a button: a
  // "not allowed" sign, or fast-forward when a skip worked.
  IconData? _osdIcon;
  bool _osdShown = false;
  Timer? _osdTimer;

  // Android: the volume level, shown for a moment when it changes.
  bool _volumeShown = false;
  Timer? _volumeTimer;

  // Desktop.
  /// Starts as the app's window is (Settings › Window), then F / F11.
  bool _fullscreen = AppWindow.isFullScreen;

  // TV.
  _TvPanel _tvPanel = _TvPanel.none;
  final _tvTransportScope = FocusScopeNode(debugLabel: 'tv transport');
  final _tvSideScope = FocusScopeNode(debugLabel: 'tv sidebar');
  final _tvPlayFocus = FocusNode(debugLabel: 'tv play');
  final _tvTimelineFocus = FocusNode(debugLabel: 'tv timeline');
  String? _tvSubmenu; // null: the sidebar's main list
  // The side menu's rows that open a submenu: Back lands on the one it
  // came from, not the top of the list.
  final Map<String, FocusNode> _tvRowFocus = {};
  FocusNode _tvRow(String key) => _tvRowFocus.putIfAbsent(key, () => FocusNode(debugLabel: 'tv $key'));
  // A submenu's ticked row (the playing chapter, track, title): it opens there.
  final FocusNode _tvCheckedFocus = FocusNode(debugLabel: 'tv checked');
  Timer? _tvHide;

  // Mobile: "-10 s" / "+10 s" flash after a double tap.
  String? _seekFlash;
  bool _seekFlashLeft = false;
  Timer? _seekFlashTimer;

  bool get _isBluray => widget.disc.kind == DiscKind.bluray;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_keepFocus);
    // The controls start shown: start their hide timer too, or the first
    // tap would hide controls the user can't see over a dark opening.
    WidgetsBinding.instance.addPostFrameCallback((_) => _showControls());
    _enterAndroidPlayer();
    _start();
  }

  /// The remote (arrow keys, Enter) must reach the disc. Widgets on the
  /// shelf behind the player can take keyboard focus after it opened (a
  /// disc case that autofocuses when the shelf rebuilds), and then every
  /// key went to them. While the player is the top screen, take it back.
  /// Pop-up menus and dialogs are screens of their own, so they keep theirs.
  void _keepFocus() {
    bool ours() => _keys.hasFocus || _controlsScope.hasFocus || _tvTransportScope.hasFocus || _tvSideScope.hasFocus;
    if (!mounted || ours()) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !ours() && ModalRoute.of(context)?.isCurrent == true) _keys.requestFocus();
    });
  }

  Future<void> _start() async {
    // Developer aid: BEAMDISC_MPV_LOGFILE=<path> writes mpv's log there.
    final logFile = devEnv['BEAMDISC_MPV_LOGFILE'];
    if (logFile != null && logFile.isNotEmpty) await _mpv.setProperty('log-file', logFile);
    // Developer aid: BEAMDISC_MPV_IPC=<pipe name> opens mpv's JSON IPC there.
    final ipc = devEnv['BEAMDISC_MPV_IPC'];
    if (ipc != null && ipc.isNotEmpty) await _mpv.setProperty('input-ipc-server', ipc);
    // Developer aid: BEAMDISC_STATS=1 prints playback statistics every 2 s
    // (on Android to the system log, tag "flutter").
    if (devEnv['BEAMDISC_STATS'] == '1') {
      SchedulerBinding.instance.addTimingsCallback(_countFrames);
      _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) => _printStats());
    }
    // Play the disc with its menus, like putting it in a player.
    await _mpv.setProperty('disc-menu', 'yes');
    // media_kit draws text subtitles itself and turns mpv's off. A DVD's
    // menu highlights and its subtitles are pictures that only mpv draws,
    // so mpv draws them all (media_kit's own layer is off, see build()).
    await _mpv.setProperty('sub-visibility', 'yes');
    // Subtitles start only when the disc turns them on or the user picks
    // some. media_kit asks mpv to fall back on any subtitle it finds, and on
    // a DVD that was whichever stream turned up first: a language nobody
    // chose, or the closed captions hidden in the video.
    await _mpv.setProperty('subs-fallback', 'no');
    // Interlaced discs (TV material, 1080i) show combing on motion unless
    // deinterlaced; mpv's default is off. "auto" deinterlaces only frames
    // the disc marks as interlaced, on the GPU when decoding there.
    await _mpv.setProperty('deinterlace', VideoPrefs.mpvValue(await VideoPrefs.deinterlace()));
    // Picture shape: trust the video stream's own aspect flag (MPEG-2 sends
    // it with every sequence) over the one mpv reads from the disc's IFO
    // when the stream is first set up. That one goes stale when a 4:3 menu
    // leads to a 16:9 film, or a 352-wide title follows a 720-wide one, and
    // the film came out squeezed. The IFO
    // value stays as the fallback for a stream without one.
    await _mpv.setProperty('video-aspect-method', 'bitstream');
    await _paceToDisplay();
    if (Platform.isAndroid) await _setUpAndroidVideo();
    // Subtitle look from Settings. The colour is never applied to menus
    // (mpv leaves them alone); size and height are reset while one is up.
    final subColor = (await SubtitlePrefs.color()).mpv;
    if (subColor != null) await _mpv.setProperty('sub-image-color', subColor);
    _subScale = await SubtitlePrefs.scale();
    _subRaise = await SubtitlePrefs.raise();
    await _applySubLayout(menu: false);
    _skipEnabled = await PlayerPrefs.skipButton();
    _rememberVolume = await PlayerPrefs.rememberVolume();
    if (_rememberVolume) await _mpv.setProperty('volume', (await PlayerPrefs.volume()).toStringAsFixed(0));
    final structure = widget.api.structure(widget.disc);
    structure.then((s) {
      _set(() => _structure = s);
      _applyDeclaredAspect();
      // Games and galleries kept in titles: their buttons work like a menu's.
      final buttons = s?.buttonTitles ?? '';
      if (mounted && buttons.isNotEmpty) _mpv.setProperty('dvd-button-titles', buttons);
    });
    if (widget.fastPlay) _fastPending = true;
    _resumeTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_playing) _saveResume();
    });
    // Tell the server what's playing, for its activity list.
    _reportPlaying();
    _reportTimer = Timer.periodic(const Duration(seconds: 10), (_) => _reportPlaying());
    await _watch('disc-menu-active', (v) async {
      final menu = v == 'yes';
      if (menu == _menu) return;
      _set(() {
        _menu = menu;
        _steering = _steered = false;
      });
      if (menu) _popupWait?.cancel();
      _maybeOfferNext();
      _applyDeclaredAspect();
      if (_subsOff) _mpv.setProperty('sid', menu ? 'auto' : 'no');
      _applySubLayout(menu: menu);
      // A menu that appeared under a still mouse: is it on a button?
      if (menu && _lastHoverPos != null && _lastHoverBox != null) {
        final at = _onPicture(_lastHoverPos!, _lastHoverBox!);
        if (at != null) _nav('mouse-move', at);
      }
    });
    await _watch('disc-menu-buttons', (v) async {
      final b = v == 'yes';
      if (b == _menuButtons) return;
      _set(() {
        _menuButtons = b;
        if (b) {
          _menuSeen = true;
          _tvPanel = _TvPanel.none;
          _showControls(); // briefly show the hint, then get out of the way
        }
      });
    });
    await _watch('disc-menu-pointer', (v) async => _set(() => _overButton = v == 'button'));
    await _watch('disc-menu-call-allowed', (v) async => _set(() => _menuCallAllowed = v != 'no'));
    await _watch('video-params/h', (v) async {
      _videoHeight = int.tryParse(v) ?? 0;
      await _maybeMatchRefresh();
      // The window may be on another screen by now, or the rate changed.
      await _paceToDisplay();
    });
    await _watch('container-fps', (v) async {
      final f = double.tryParse(v) ?? 0;
      if (f == _containerFps) return;
      _containerFps = f;
      _maybeMatchRefresh();
    });
    await _watch('video-params/dw', (v) async {
      _videoSize = Size(double.tryParse(v) ?? 0, _videoSize.height);
      _fitWindow();
    });
    await _watch('video-params/dh', (v) async {
      _videoSize = Size(_videoSize.width, double.tryParse(v) ?? 0);
      _fitWindow();
    });
    await _watch('video-params/aspect', (v) async {
      final a = double.tryParse(v);
      if (a != null && a > 0) _set(() => _aspect = a);
    });
    await _watch('chapter', (v) async => _set(() => _chapter = int.tryParse(v) ?? -1));
    await _watch('chapters', (v) async => _set(() => _chapters = int.tryParse(v) ?? 0));
    await _watch('chapter-list', (v) async => _set(() => _chapterStarts = _parseChapters(v)));
    await _watch('current-edition', (v) async {
      _maybeOfferNext(); // before the title changes: was the film at its end?
      _set(() => _title = int.tryParse(v) ?? -1);
      _applyDeclaredAspect();
    });
    await _watch('editions', (v) async => _loadTitles());
    _showClosedCaptions = await PlaybackPrefs.closedCaptions();
    await _watch('track-list', (v) async {
      try {
        final list = jsonDecode(v);
        if (list is! List) return;
        final tracks = [for (final t in list) if (t is Map) t.cast<String, dynamic>()];
        // The selected tracks, from the list too: a DVD can switch its
        // subtitles off (or on) without mpv reporting a change of "sid".
        String chosen(String type) =>
            '${tracks.where((t) => t['type'] == type && t['selected'] == true).firstOrNull?['id'] ?? 'no'}';
        _set(() {
          _mpvTracks = tracks;
          _sid = chosen('sub');
          _aid = chosen('audio');
        });
      } catch (_) {}
    });
    await _watch('aid', (v) async => _set(() => _aid = v));
    await _watch('sid', (v) async => _set(() => _sid = v));
    await _watch('volume', (v) async => _set(() => _volume = double.tryParse(v) ?? _volume));
    await _watch('mute', (v) async => _set(() => _muted = v == 'yes'));
    _subs.addAll([
      _player.stream.error.listen((e) => _lastError = e),
      _player.stream.tracks.listen((_) => _set(() {})),
    ]);
    // The disc is loaded with "loadfile" (see disc_loader.dart), which
    // media_kit's own playback state doesn't follow: read mpv's state.
    await _watch('pause', (v) async {
      _set(() => _playing = v == 'no');
      _keepDrawing();
    });
    await _watch('time-pos', (v) async {
      final t = double.tryParse(v);
      if (t != null) _moveTo(Duration(milliseconds: (t * 1000).round()));
      _maybeMarkWatched();
      _maybeOfferNext();
    });
    await _watch('duration', (v) async {
      final t = double.tryParse(v);
      _set(() => _dur = t == null ? Duration.zero : Duration(milliseconds: (t * 1000).round()));
    });
    await _watch('vo-configured', (v) async {
      _voConfigured = v == 'yes';
      _updateSpinner();
    });
    await _watch('paused-for-cache', (v) async {
      _waitingForData = v == 'yes';
      _updateSpinner();
    });
    await _watch('idle-active', (v) async {
      if (v == 'no') {
        _sawActive = true;
      } else if (v == 'yes' && _sawActive) {
        // mpv went idle after starting the disc: it couldn't go on.
        _set(() => _fatal = _lastError ?? 'The disc stopped unexpectedly.');
        _updateSpinner();
        widget.api.report('error', 'playback',
            'Playback of "${widget.disc.title}" stopped at ${_fmt(_pos)}: $_fatal', disc: widget.disc);
      }
    });
    if (widget.fastPlay) await _mpv.setProperty('mute', 'yes');
    await loadDisc(_mpv, widget.api.imageUrl(widget.disc), widget.api.authHeaders);
    if (widget.fastPlay) {
      await _fastPlay(await structure);
    } else if (widget.disc.kind == DiscKind.dvdVideo && widget.dvdStart == DvdStart.menu) {
      await _skipToDvdMenu();
    }
  }

  void _maybeMarkWatched() {
    if (_markedWatched || _menu) return;
    if (!_pastTheEnd) return;
    _markedWatched = true;
    _lastSaved = null;
    // The server also forgets the resume point.
    widget.api.setWatched(widget.disc, true).catchError((_) => widget.disc.meta);
  }

  /// On Android the film takes the whole screen: the status and navigation
  /// bars hide (a swipe from the edge brings them back for a moment), and a
  /// phone turns to landscape either way round.
  void _enterAndroidPlayer() {
    if (!Platform.isAndroid) return;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (_ui == UiMode.mobile) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    }
  }

  /// Android and Linux: while a disc plays, draw on every screen refresh.
  /// mpv hands each video frame to Flutter, which is otherwise idle between
  /// frames;
  /// waking it up takes a varying part of a refresh, so a film frame meant
  /// for 2 refreshes (a DVD's 3:2 cadence: 2, 3, 2, 3) could stay for 1 or
  /// 4, a visible judder. Drawing every refresh picks up each frame at the
  /// next one. Measured on a 60 Hz phone screen: 135 of 144 film frames held
  /// for their 2 or 3 refreshes, against 85 when idle between frames. Stops
  /// while paused (nothing new to show). Windows needs none of this: its
  /// video output is paced to the monitor's own refresh.
  void _keepDrawing() {
    if (!(Platform.isAndroid || Platform.isLinux) || _drawing || !_playing || !mounted) return;
    _drawing = true;
    SchedulerBinding.instance.scheduleFrameCallback(_drawFrame);
    SchedulerBinding.instance.scheduleFrame();
  }

  bool _drawing = false;

  /// Developer aid: BEAMDISC_IDLE_BETWEEN_FRAMES=1 draws only when needed,
  /// as before.
  static final _idleBetweenFrames = devEnv['BEAMDISC_IDLE_BETWEEN_FRAMES'] == '1';

  void _drawFrame(Duration _) {
    if (!mounted || !_playing || _idleBetweenFrames) {
      _drawing = false;
      return;
    }
    SchedulerBinding.instance.scheduleFrameCallback(_drawFrame);
    SchedulerBinding.instance.scheduleFrame();
  }

  /// Back on the shelf the bars return, and the screen turns the way the
  /// phone's own setting says: portrait with auto-rotate off (Android
  /// offers its rotate button when the phone is turned), or with the phone.
  void _leaveAndroidPlayer() {
    if (!Platform.isAndroid) return;
    if (_androidModeSet) _androidWindow.invokeMethod<void>('setDisplayMode', 0).catchError((_) {});
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations([]);
  }

  static const _androidWindow = MethodChannel('app.beamdisc.beamdisc/android_tv');
  bool _androidModeSet = false;
  double _androidModeFps = 0;

  /// Show the disc at a refresh rate that is a whole multiple of its frame
  /// rate (60 Hz for an NTSC DVD on a 120 Hz phone). Developer aid:
  /// BEAMDISC_ANDROID_HZ=(a rate) picks the rate, 0 leaves the screen alone.
  Future<void> _matchAndroidDisplay() async {
    if (_videoHeight <= 0 || (_isBluray && _containerFps <= 0)) return;
    final fps = discFps(bluray: _isBluray, height: _videoHeight, containerFps: _containerFps);
    if (fps == _androidModeFps) return;
    _androidModeFps = fps;
    final prefer = double.tryParse(devEnv['BEAMDISC_ANDROID_HZ'] ?? '');
    if (prefer == 0) return;
    // A TV's picture goes dark for a moment at each switch: only when asked.
    if (prefer == null && await androidIsTelevision() && !await VideoPrefs.matchRefresh()) return;
    try {
      final list = await _androidWindow.invokeMethod<List<Object?>>('displayModes') ?? const [];
      final modes = [
        for (final m in list)
          if (m is List && m.length == 2 && m[0] is int && m[1] is num) (m[0] as int, (m[1] as num).toDouble())
      ];
      final id = pickAndroidMode(fps: fps, modes: modes, prefer: prefer);
      if (id == null || !mounted) return;
      await _androidWindow.invokeMethod<void>('setDisplayMode', id);
      _androidModeSet = true;
    } on PlatformException {
      // left as it is
    } on MissingPluginException {
      // left as it is
    }
  }

  Future<void> _setUpAndroidVideo() async {
    // The video plugin sets its own decoder options when it creates its
    // output: these must come after that.
    try {
      await _video.platform.future.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      return;
    }
    for (final o in androidVideoOptions(kind: widget.disc.kind, arm32: isArm32).entries) {
      await _mpv.setProperty(o.key, o.value);
    }
    final hw = devEnv['BEAMDISC_ANDROID_HWDEC'];
    if (hw != null && hw.isNotEmpty) await _mpv.setProperty('hwdec', hw);
  }

  /// The video's own display size (a 4:3 DVD 640x480, 16:9 853x480).
  Size _videoSize = Size.zero;

  /// The picture's area on screen, from the last layout.
  Size _pictureBox = Size.zero;

  /// What the window was last fitted to: video size and the app around it.
  String _fittedFor = '';

  /// Windowed in the Desktop layout, the window takes the shape of the
  /// video: its own size when the disc starts, and again whenever the
  /// picture changes shape (a 4:3 menu leading to a 16:9 film).
  void _fitWindow() {
    if (!AppWindow.supported || _ui != UiMode.desktop || _fullscreen) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _fullscreen || _videoSize.width < 16 || _videoSize.height < 16) return;
      if (_pictureBox.isEmpty) return;
      final view = View.of(context);
      final dpr = MediaQuery.of(context).devicePixelRatio; // includes the interface size
      final extraW = (view.physicalSize.width - _pictureBox.width * dpr).round().clamp(0, 20000);
      final extraH = (view.physicalSize.height - _pictureBox.height * dpr).round().clamp(0, 20000);
      final key = '${_videoSize.width.round()}x${_videoSize.height.round()}+${extraW}x$extraH';
      if (key == _fittedFor) return;
      _fittedFor = key;
      AppWindow.fitVideo(_videoSize.width.round(), _videoSize.height.round(), extraW, extraH);
    });
  }

  double _pacedHz = 0;

  /// Settings › Picture › Smooth motion: pace frames to the screen's real
  /// refresh rather than to the audio clock. The picture reaches the screen
  /// through Flutter, which shows it at its next vsync; paced to the audio,
  /// mpv's frames fell either side of those vsyncs at random and were held
  /// for 1, 2 or 3 refreshes. Display-sync gives every refresh a frame
  /// (mpv learns the vsyncs from the swaps the video plugin reports), and
  /// where a disc frame spans part of a refresh, the two frames are blended
  /// for that one refresh only ("oversample"), which keeps the picture
  /// sharp. The audio is resampled by a hair to stay in step.
  Future<void> _paceToDisplay() async {
    if (!await VideoPrefs.smoothMotion()) return;
    // The video plugin sets video-sync=audio when it creates its output:
    // these must come after that.
    try {
      await _video.platform.future.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      return;
    }
    final hz = await AppWindow.displayHz();
    if (!mounted || hz == null || (hz - _pacedHz).abs() < 0.001) return;
    _pacedHz = hz;
    await _mpv.setProperty('display-fps-override', hz.toStringAsFixed(6));
    await _mpv.setProperty('video-sync', 'display-resample');
    await _mpv.setProperty('interpolation', 'yes');
    await _mpv.setProperty('tscale', 'oversample');
  }

  /// Switch the screen to a refresh rate that shows this disc's frames
  /// evenly, if it isn't at one (Settings › Picture › Smooth motion, when
  /// the user also chose to switch the screen).
  Future<void> _maybeMatchRefresh() async {
    if (Platform.isAndroid) return _matchAndroidDisplay();
    if (_refreshTried || !Platform.isWindows || _videoHeight <= 0) return;
    if (_isBluray && _containerFps <= 0) return;
    _refreshTried = true;
    if (!await VideoPrefs.matchRefresh()) return;
    final screen = await AppWindow.refreshRates();
    if (screen == null || !mounted) return;
    final fps = discFps(bluray: _isBluray, height: _videoHeight, containerFps: _containerFps);
    final hz = pickRefresh(fps: fps, current: screen.current, rates: screen.rates);
    if (hz != null) await AppWindow.setRefresh(hz);
  }

  /// At the end of the main film, ask whether to go back to the disc's menu
  /// or on to the next disc of the set. The end is the film's last couple
  /// of seconds, or the disc leaving the film (for its menu or another
  /// title) once the last chapter was reached.
  void _maybeOfferNext() {
    if (_nextAsked || widget.disc.set?.next == null || _fastPending) return;
    if (!_menu && _endsTheDisc) {
      if (_pastTheEnd) _wasAtEnd = true;
      if (_pos > Duration.zero && _dur - _pos <= const Duration(seconds: 2)) _offerNext();
      return;
    }
    if (_wasAtEnd) _offerNext();
  }

  /// The title playing is the one that ends the disc: its main film (the
  /// longest programme title), or on a series' disc also its last episode.
  bool get _endsTheDisc {
    if (_playingClass != TitleClass.main || _dur < const Duration(minutes: 20)) return false;
    final s = _structure;
    if (s == null) return true;
    final secs = _dur.inMilliseconds / 1000;
    final t = s.isBluray
        ? s.titles.where((x) => (x.seconds - secs).abs() <= 1.5).firstOrNull
        : s.dvdTitle(_title);
    if (t == null) return true;
    if (identical(t, s.mainTitle)) return true;
    if (widget.disc.set?.tv != true) return false;
    final mains = s.titles.where((x) => x.cls == TitleClass.main);
    return mains.isNotEmpty && identical(t, mains.reduce((a, b) => b.n > a.n ? b : a));
  }

  Future<void> _offerNext() async {
    _nextAsked = true;
    final Disc next;
    try {
      next = await widget.api.disc(widget.disc.set!.next!);
    } catch (_) {
      return; // gone since the list was read
    }
    if (!mounted) return;
    String where(Disc x, {bool season = true}) =>
        [if (season && x.seasonLabel != null) x.seasonLabel!, x.discLabel ?? 'the next disc'].join(' · ');
    final newSeason = next.set?.season != widget.disc.set?.season;
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('End of ${where(widget.disc)}'),
        content: Text('Next: ${next.displayTitle}, ${where(next, season: newSeason)}.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Return to the disc menu')),
          FilledButton.icon(
            autofocus: true,
            onPressed: () => Navigator.pop(c, true),
            icon: const Icon(Icons.skip_next),
            label: Text('Play ${where(next, season: newSeason)}'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (go == true) {
      _handingOff = true;
      Navigator.of(context).pushReplacement(MaterialPageRoute(
          builder: (_) => PlayerScreen(
              api: widget.api,
              disc: next,
              dvdStart: widget.dvdStart,
              uiMode: widget.uiMode,
              fastPlay: widget.fastPlay)));
    } else if (go == false && !_menu) {
      _menuCall(_isBluray ? 'menu' : 'title-menu');
    }
  }

  /// The main film has reached its last chapter (the end credits, as a
  /// rule), or 95% of its length when it has one chapter or none. Some
  /// discs end a title with a stub chapter of a second or so; chapters
  /// shorter than 30 s at the end don't count as the last one.
  bool get _pastTheEnd {
    if (_playingClass != TitleClass.main || _dur < const Duration(minutes: 20)) return false;
    final last = _chapterStarts.lastWhere(
        (c) => c > Duration.zero && _dur - c >= const Duration(seconds: 30),
        orElse: () => Duration.zero);
    if (last > Duration.zero) return _pos >= last;
    return _pos.inSeconds >= _dur.inSeconds * 0.95;
  }

  Timer? _reportTimer;

  void _reportPlaying() {
    widget.api
        .reportPlaying(widget.disc, pos: _pos.inSeconds, dur: _dur.inSeconds, paused: !_playing)
        .catchError((_) {});
  }

  /// Save where the user is in the main film (not menus, warnings or
  /// extras), at most every 15 s while playing and once more on leaving.
  void _saveResume({bool leaving = false}) {
    if (_markedWatched || _menu || _fastPending || _playingClass != TitleClass.main || _title < 0) return;
    if (_dur.inSeconds <= 0) return;
    // The first minute isn't worth resuming; the end is "watched".
    if (_pos < const Duration(minutes: 1) || _pastTheEnd) return;
    final r = ResumePoint(_title, Duration(seconds: _pos.inSeconds), Duration(seconds: _dur.inSeconds));
    final last = _lastSaved;
    if (!leaving && last != null && last.title == r.title && (last.position - r.position).abs() < const Duration(seconds: 10)) {
      return;
    }
    _lastSaved = r;
    widget.api.setResume(widget.disc, r).catchError((_) => widget.disc.meta);
  }

  /// Start the disc's main film. DVD: mpv's editions are the disc's titles
  /// in order. Blu-ray: an edition's name carries its playlist ("(00800.mpls)").
  Future<void> _fastPlay(DiscStructure? s) async {
    bool gone() => !mounted;
    var ok = false;
    try {
      final main = s?.mainTitle;
      final resume = widget.resume;
      if (main == null && resume == null) return;
      if (!await waitForProperty(_mpv, 'editions', (v) => (int.tryParse(v) ?? 0) > 0, const Duration(seconds: 60),
          cancelled: gone)) {
        return;
      }
      int? target;
      if (resume != null) {
        target = resume.title;
      } else if (!s!.isBluray) {
        target = main!.n - 1;
      } else {
        final tag = '(${main!.n.toString().padLeft(5, '0')}.mpls)';
        try {
          final list = jsonDecode(await _mpv.getProperty('edition-list')) as List;
          for (final e in list) {
            if (e is Map && (e['title'] as String? ?? '').contains(tag)) target = e['id'] as int?;
          }
        } catch (_) {}
      }
      if (target == null) return;
      // The disc may refuse a jump for a moment (while it starts up): try a
      // few times.
      for (var i = 0; i < 4 && !ok && !gone(); i++) {
        await _mpv.setProperty('edition', '$target');
        ok = await waitForProperty(_mpv, 'current-edition', (v) => v == '$target', const Duration(seconds: 5),
            cancelled: gone);
      }
      // Back to where the user stopped, a few seconds early to pick up the
      // thread.
      if (ok && resume != null && resume.position > const Duration(seconds: 10)) {
        await waitForProperty(_mpv, 'time-pos', (v) => double.tryParse(v) != null, const Duration(seconds: 10),
            cancelled: gone);
        final at = resume.position - const Duration(seconds: 5);
        await _mpv.command(['seek', '${at.inSeconds}', 'absolute']);
      }
    } finally {
      if (mounted) {
        await _mpv.setProperty('mute', 'no');
        _set(() => _fastPending = false);
        if (!ok && _fatal == null) _toast("Couldn't go straight to the film, so the disc plays from the start.");
      }
    }
  }

  static List<Duration> _parseChapters(String json) {
    try {
      final list = jsonDecode(json);
      if (list is! List) return const [];
      return [
        for (final c in list)
          if (c is Map && c['time'] is num) Duration(milliseconds: ((c['time'] as num) * 1000).round()),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// See [skipToDvdMenu]: tells the user if the disc doesn't allow it.
  Future<void> _skipToDvdMenu() async {
    final ok = await skipToDvdMenu(_mpv, cancelled: () => !mounted);
    _set(() => _jumpedToMenu = ok);
    if (ok || !mounted) return;
    _toast("This disc doesn't allow skipping to its menu, so it plays from the start.");
  }

  /// Follow the playback position. mpv reports it for every picture, up to
  /// 60 times a second, and redrawing the whole player each time took time
  /// a slow TV stick needs for the video: redraw when the clock or the
  /// timeline would visibly move.
  void _moveTo(Duration pos) {
    _pos = pos;
    // Nothing shows the position while the controls are hidden; showing
    // them redraws with the latest. (A redraw took up to 14 ms on a phone,
    // longer than a 120 Hz refresh: the video frame on screen then stayed
    // a refresh too long.)
    if (!_clockShown) return;
    if ((pos - _drawnPos).abs() < const Duration(milliseconds: 250) && pos.inSeconds == _drawnPos.inSeconds) return;
    _set(() => _drawnPos = pos);
  }

  /// Whether the position is on screen: the controls, the TV side panel,
  /// or the desktop bar of a window (always shown).
  bool get _clockShown => _controls || _tvPanel != _TvPanel.none || (_ui == UiMode.desktop && !_fullscreen);

  void _set(VoidCallback f) {
    if (mounted) setState(f);
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(text, style: TextStyle(fontSize: _ui == UiMode.tv ? 20 : null)),
        behavior: SnackBarBehavior.floating,
        width: _ui == UiMode.mobile ? null : 480,
      ));
  }

  Future<void> _loadTitles() async {
    try {
      final list = jsonDecode(await _mpv.getProperty('edition-list')) as List;
      _set(() => _titles = [
            for (final e in list)
              if (e is Map)
                _Title(e['id'] as int, (e['title'] as String?)?.trim().isNotEmpty == true
                    ? e['title'] as String
                    : 'Title ${(e['id'] as int) + 1}'),
          ]);
    } catch (_) {
      // No title list (yet): leave it empty.
    }
  }

  // ---- disc commands --------------------------------------------------------

  void _nav(String action, [Offset? at]) {
    _mpv.command([
      'discnav',
      action,
      if (at != null) ...[at.dx.toStringAsFixed(4), at.dy.toStringAsFixed(4)],
    ]);
  }

  void _togglePause() => _mpv.command(['cycle', 'pause']);
  void _chapterStep(int d) => _mpv.command(['add', 'chapter', '$d']);
  void _seek(int seconds) => _mpv.command(['seek', '$seconds', 'relative']);
  void _seekTo(Duration t) => _mpv.command(['seek', (t.inMilliseconds / 1000).toStringAsFixed(3), 'absolute']);
  void _goToChapter(int i) => _mpv.setProperty('chapter', '$i');
  void _playTitle(int id) => _mpv.setProperty('edition', '$id');
  void _setVolume(double v) {
    _mpv.setProperty('volume', v.clamp(0, 130).toStringAsFixed(0));
    _flashVolume();
  }

  void _toggleMute() {
    _mpv.command(['cycle', 'mute']);
    _flashVolume();
  }

  /// Android: show the volume level for a moment, also over a disc menu.
  void _flashVolume() {
    if (!Platform.isAndroid) return;
    _volumeTimer?.cancel();
    _set(() => _volumeShown = true);
    _volumeTimer = Timer(const Duration(milliseconds: 1500), () => _set(() => _volumeShown = false));
  }

  /// The level from [_flashVolume]: a slim bar at the right edge of the
  /// screen, whichever way up the phone is held.
  Widget _volumeIndicator() {
    final level = _muted ? 0.0 : (_volume / 100).clamp(0.0, 1.0);
    return Positioned(
      right: 0,
      top: 0,
      bottom: 0,
      child: IgnorePointer(
        child: SafeArea(
          left: false,
          child: Center(
            child: AnimatedOpacity(
              opacity: _volumeShown ? 1 : 0,
              duration: Duration(milliseconds: _volumeShown ? 120 : 400),
              child: Container(
                margin: const EdgeInsets.only(right: 20),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
                decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(24)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(
                      _muted || _volume == 0
                          ? Icons.volume_off
                          : _volume < 50
                              ? Icons.volume_down
                              : Icons.volume_up,
                      color: Colors.white,
                      size: 24),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: 6,
                    height: 150,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: Stack(children: [
                        const Positioned.fill(child: ColoredBox(color: Colors.white24)),
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: FractionallySizedBox(
                            heightFactor: level,
                            widthFactor: 1,
                            child: const ColoredBox(color: Colors.white),
                          ),
                        ),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(_muted ? 'Muted' : '${_volume.round()}%',
                      style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Subtitle size and height from Settings, during the film only: a menu's
  /// buttons are subtitle pictures too and must stay where the disc put them.
  Future<void> _applySubLayout({required bool menu}) async {
    await _mpv.setProperty('sub-scale', menu ? '1' : _subScale.toStringAsFixed(2));
    await _mpv.setProperty('sub-pos', menu ? '100' : '${100 - _subRaise}');
  }

  void _pickSubtitle(TrackChoice t) {
    _subsOff = t.id == 'no';
    // While a menu is up, "off" waits: the menu needs its highlights.
    if (_subsOff && _menu) return;
    _mpv.setProperty('sid', t.id);
  }

  void _pickAudio(TrackChoice t) => _mpv.setProperty('aid', t.id);

  /// What the playing DVD title declares (null on a Blu-ray or a menu: then
  /// mpv's own list is named instead).
  DiscTitle? get _declared => _structure?.dvdTitle(_title);

  String _aspectOverride = 'no';

  /// A DVD title is shown in the shape its title set declares, as a disc
  /// player does. Some discs flag a 4:3 film as 16:9 in the video stream
  /// itself, after the first few seconds, and the picture came out
  /// stretched. Menus and Blu-rays keep the stream's own flag (see
  /// video-aspect-method in _start).
  void _applyDeclaredAspect() {
    final t = _declared;
    final inMenu = _menu && t?.cls != TitleClass.interactive;
    final want = (inMenu ? null : t?.aspect) ?? 'no';
    if (want == _aspectOverride || !mounted) return;
    _aspectOverride = want;
    _mpv.setProperty('video-aspect-override', want);
  }

  List<TrackChoice> get _audioTracks =>
      buildTrackChoices(type: 'audio', mpvTracks: _mpvTracks, declared: _declared?.audio);
  List<TrackChoice> get _subTracks => [
        const TrackChoice('no', 'Off'),
        ...buildTrackChoices(
            type: 'sub', mpvTracks: _mpvTracks, declared: _declared?.subs, showClosedCaptions: _showClosedCaptions),
      ];
  bool _audioSelected(TrackChoice t) => t.id == _aid;
  bool _subSelected(TrackChoice t) => _subsOff || _sid == 'no' ? t.id == 'no' : t.id == _sid;
  String _audioLabel(TrackChoice t) => t.label;
  String _subLabel(TrackChoice t) => t.label;

  /// What's playing: the main programme, an extra, a short clip or a menu
  /// loop (see disc_structure.dart). Null before anything plays.
  TitleClass? get _playingClass {
    if (_dur == Duration.zero) return null;
    final secs = _dur.inMilliseconds / 1000;
    return _structure?.classify(edition: _title, seconds: secs) ?? DiscStructure.byLength(secs);
  }

  /// Playback controls only for the programme, not menus or what plays
  /// around them.
  bool get _programme => isProgramme(menuActive: _menu, menuSeen: _menuSeen, playing: _playingClass);

  // ---- skip button ----------------------------------------------------------

  /// What the disc plays before its menu (warnings, trailers, logos): not a
  /// menu, not the main programme, and the menu hasn't been reached yet.
  bool get _skippable {
    final c = _playingClass;
    return _fatal == null && !_onMenu && !_menuSeen && !_jumpedToMenu && c != null && c != TitleClass.main;
  }

  bool get _skipVisible => _skippable && DateTime.now().isBefore(_skipUntil);

  void _showSkip() {
    if (!_skipEnabled || !_skippable) return;
    _skipUntil = DateTime.now().add(const Duration(seconds: 10));
    _skipTimer?.cancel();
    _skipTimer = Timer(const Duration(seconds: 10), () => _set(() {}));
    _set(() {});
  }

  /// Called on every build: a new skippable title shows the button.
  void _checkSkip() {
    if (!_skipEnabled || !_skippable || _skipShownFor == _title) return;
    _skipShownFor = _title;
    WidgetsBinding.instance.addPostFrameCallback((_) => _showSkip());
  }

  /// The Skip button.
  Future<void> _skip() async {
    if (!_menuCallAllowed) {
      _toast("This disc can't be skipped here.");
      return;
    }
    await _trySkip(quiet: true);
  }

  /// A skip asked for with a key, remote, gamepad or click during what the
  /// disc plays before its menu, with or without the Skip button: it skips
  /// to the menu if the disc allows it, with a fast-forward sign, or shows
  /// the "not allowed" sign, as a disc player would.
  Future<void> _trySkip({bool quiet = false}) async {
    if (!_skippable || _skipping) return;
    if (!_menuCallAllowed) return _osd(Icons.block);
    _set(() => _skipping = true);
    _osd(Icons.fast_forward_rounded);
    final ok = await jumpToMenu(_mpv, bluray: _isBluray, cancelled: () => !mounted);
    _set(() {
      _skipping = false;
      _jumpedToMenu = ok;
    });
    if (!ok) {
      _osd(Icons.block);
      if (quiet) _toast("This disc can't be skipped here.");
    }
  }

  /// A disc menu asked for (Top menu, Root menu) where the disc forbids it:
  /// the "not allowed" sign instead of nothing happening.
  void _menuCall(String action) {
    if (!_menu && !_menuCallAllowed) return _osd(Icons.block);
    _nav(action);
  }

  void _osd(IconData icon) {
    _osdTimer?.cancel();
    _set(() {
      _osdIcon = icon;
      _osdShown = true;
    });
    _osdTimer = Timer(const Duration(milliseconds: 1300), () => _set(() => _osdShown = false));
  }

  /// The sign from [_osd], top left over the picture, in every interface.
  Widget _osdSign() {
    final icon = _osdIcon;
    return Positioned(
      left: 32,
      top: 28,
      child: IgnorePointer(
        child: AnimatedOpacity(
          opacity: _osdShown ? 1 : 0,
          duration: Duration(milliseconds: _osdShown ? 150 : 450),
          child: icon == null
              ? const SizedBox()
              : Icon(
                  icon,
                  size: 84,
                  color: icon == Icons.block ? const Color(0xFFE53935) : Colors.white,
                  shadows: const [Shadow(color: Colors.black87, blurRadius: 12)],
                ),
        ),
      ),
    );
  }

  /// The Skip button, for every interface. [focusable]: TV focus ring.
  Widget _skipButton({double scale = 1}) {
    final allowed = _menuCallAllowed;
    return AnimatedOpacity(
      opacity: _skipVisible ? 1 : 0,
      duration: const Duration(milliseconds: 400),
      child: IgnorePointer(
        ignoring: !_skipVisible,
        child: Material(
          color: allowed ? Colors.white : Colors.white24,
          borderRadius: BorderRadius.circular(8 * scale),
          child: InkWell(
            borderRadius: BorderRadius.circular(8 * scale),
            onTap: _skip,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 20 * scale, vertical: 12 * scale),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('Skip to menu',
                    style: TextStyle(
                        color: allowed ? Colors.black : Colors.white54,
                        fontSize: 16 * scale,
                        fontWeight: FontWeight.w600)),
                SizedBox(width: 6 * scale),
                _skipping
                    ? SizedBox(
                        width: 18 * scale,
                        height: 18 * scale,
                        child: const CircularProgressIndicator(strokeWidth: 2))
                    : Icon(Icons.skip_next, size: 22 * scale, color: allowed ? Colors.black : Colors.white54),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  // ---- controls visibility --------------------------------------------------

  void _showControls() {
    _hide?.cancel();
    if (!_controls) _set(() => _controls = true);
    _hide = Timer(Duration(seconds: _ui == UiMode.mobile ? 4 : 3), () {
      // Keep the bar while the user is using it.
      if (!_controlsScope.hasFocus && mounted) setState(() => _controls = false);
    });
  }

  void _hideControls() {
    _hide?.cancel();
    _set(() => _controls = false);
    _keys.requestFocus();
  }

  // ---- input ----------------------------------------------------------------

  bool _isSelectKey(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.enter ||
      k == LogicalKeyboardKey.numpadEnter ||
      k == LogicalKeyboardKey.select ||
      k == LogicalKeyboardKey.gameButtonA;

  bool _isBackKey(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.escape ||
      k == LogicalKeyboardKey.goBack ||
      k == LogicalKeyboardKey.browserBack ||
      k == LogicalKeyboardKey.gameButtonB;

  Map<LogicalKeyboardKey, String> get _dirs => {
    LogicalKeyboardKey.arrowUp: 'up',
    LogicalKeyboardKey.arrowDown: 'down',
    LogicalKeyboardKey.arrowLeft: 'left',
    LogicalKeyboardKey.arrowRight: 'right',
  };

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (_ui == UiMode.tv) return _onKeyTv(e);
    final k = e.logicalKey;
    if (_ui == UiMode.desktop) {
      final r = _onKeyDesktop(e);
      if (r != KeyEventResult.ignored) return r;
    }
    final inBar = _controls && _controlsScope.hasFocus;

    if (_isBackKey(k)) {
      if (inBar) {
        _hideControls();
      } else if (!_controls) {
        _showControls();
        _controlsScope.requestFocus();
      } else {
        Navigator.of(context).maybePop();
      }
      return KeyEventResult.handled;
    }
    // When the bar has focus, arrows move between its buttons.
    if (inBar) {
      _showControls();
      return KeyEventResult.ignored;
    }

    if (_menu) {
      if (_dirs.containsKey(k)) return _did(() => _nav(_dirs[k]!));
      if (_isSelectKey(k) || k == LogicalKeyboardKey.space) return _did(() => _nav('select'));
    } else {
      if (k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.mediaPlayPause || _isSelectKey(k)) {
        return _did(() {
          _togglePause();
          _showControls();
        });
      }
      // Seeking and the bar are for the programme only. Before the menu,
      // the skip keys try to skip, as on a disc player.
      if (!_programme) return _isSkipKey(k) && _skippable ? _did(_trySkip) : _commonKeys(k);
      if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.mediaRewind) return _did(() => _seek(-10));
      if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.mediaFastForward) return _did(() => _seek(10));
      if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
        return _did(() {
          _showControls();
          _controlsScope.requestFocus();
        });
      }
    }
    return _commonKeys(k);
  }

  /// Keys, remote buttons and gamepad buttons that mean "skip ahead".
  bool _isSkipKey(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.arrowRight ||
      k == LogicalKeyboardKey.mediaFastForward ||
      k == LogicalKeyboardKey.mediaTrackNext ||
      k == LogicalKeyboardKey.pageDown ||
      k == LogicalKeyboardKey.gameButtonRight1 ||
      k == LogicalKeyboardKey.gameButtonRight2;

  /// Keys every interface understands, menu or not.
  KeyEventResult _commonKeys(LogicalKeyboardKey k) {
    if (_skippable && _isSkipKey(k)) return _did(_trySkip);
    // Gamepad: X play/pause, Y top menu, View root menu, bumpers chapters,
    // triggers ±10 s, Start the controls (the TV layout's side menu takes
    // Start before this).
    if (k == LogicalKeyboardKey.gameButtonX && !_menu) return _did(_togglePause);
    if (k == LogicalKeyboardKey.gameButtonY) return _did(() => _menuCall('title-menu'));
    if (k == LogicalKeyboardKey.gameButtonSelect) return _did(() => _menuCall('menu'));
    if (k == LogicalKeyboardKey.gameButtonLeft1) return _did(() => _chapterStep(-1));
    if (k == LogicalKeyboardKey.gameButtonRight1) return _did(() => _chapterStep(1));
    if (_programme && !_menu) {
      if (k == LogicalKeyboardKey.gameButtonLeft2) return _did(() => _seek(-10));
      if (k == LogicalKeyboardKey.gameButtonRight2) return _did(() => _seek(10));
    }
    if (k == LogicalKeyboardKey.gameButtonStart && _ui != UiMode.tv) {
      return _did(() {
        _showControls();
        _controlsScope.requestFocus();
      });
    }
    if (k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.mediaTrackNext) return _did(() => _chapterStep(1));
    if (k == LogicalKeyboardKey.pageUp || k == LogicalKeyboardKey.mediaTrackPrevious) return _did(() => _chapterStep(-1));
    if (k == LogicalKeyboardKey.keyM || k == LogicalKeyboardKey.contextMenu) return _did(() => _menuCall('menu'));
    if (k == LogicalKeyboardKey.keyT) return _did(() => _menuCall('title-menu'));
    if (k == LogicalKeyboardKey.keyP) return _did(() => _nav('popup'));
    if (k == LogicalKeyboardKey.backspace) return _did(() => _nav('prev'));
    if (k == LogicalKeyboardKey.colorF0Red) return _did(() => _nav('red'));
    if (k == LogicalKeyboardKey.colorF1Green) return _did(() => _nav('green'));
    if (k == LogicalKeyboardKey.colorF2Yellow) return _did(() => _nav('yellow'));
    if (k == LogicalKeyboardKey.colorF3Blue) return _did(() => _nav('blue'));
    if (k == LogicalKeyboardKey.audioVolumeUp) return _did(() => _setVolume(_volume + 5));
    if (k == LogicalKeyboardKey.audioVolumeDown) return _did(() => _setVolume(_volume - 5));
    if (k == LogicalKeyboardKey.audioVolumeMute) return _did(_toggleMute);
    return KeyEventResult.ignored;
  }

  KeyEventResult _did(void Function() f) {
    f();
    return KeyEventResult.handled;
  }

  /// Where the picture is inside the widget (letterboxed, like BoxFit.contain).
  Rect _pictureRect(Size box) {
    var w = box.width, h = box.width / _aspect;
    if (h > box.height) {
      h = box.height;
      w = h * _aspect;
    }
    return Rect.fromLTWH((box.width - w) / 2, (box.height - h) / 2, w, h);
  }

  /// A point in the widget as 0..1 coordinates on the picture, or null if
  /// it's in the black bars.
  Offset? _onPicture(Offset p, Size box) {
    final r = _pictureRect(box);
    if (!r.contains(p)) return null;
    return Offset((p.dx - r.left) / r.width, (p.dy - r.top) / r.height);
  }

  void _hover(Offset p, Size box) {
    _lastHoverPos = p;
    _lastHoverBox = box;
    // Mobile is touch-first: taps show and hide the controls, so a mouse
    // passing over doesn't (the tap that follows would hide them again).
    if (_ui != UiMode.mobile) _showControls();
    if (!_menu) return;
    // Throttle: a mouse can report far more often than a menu can redraw.
    final now = DateTime.now();
    if (now.difference(_lastMouseMove) < const Duration(milliseconds: 40)) return;
    _lastMouseMove = now;
    final at = _onPicture(p, box);
    if (at != null) {
      _nav('mouse-move', at);
    } else if (_overButton) {
      _set(() => _overButton = false); // into the black bars
    }
  }

  /// A tap or click on the picture: a menu button, or show/hide the controls.
  void _tap(Offset p, Size box) {
    if (_menu) {
      final at = _onPicture(p, box);
      if (at != null) return _nav('mouse-click', at);
    }
    if (_skippable) {
      // With the Skip button off, a click is the skip.
      if (!_skipEnabled && _ui == UiMode.desktop) {
        _trySkip();
        return;
      }
      _showSkip();
    }
    _controls ? _hideControls() : _showControls();
  }

  @override
  void dispose() {
    _saveResume(leaving: true);
    _resumeTimer?.cancel();
    _reportTimer?.cancel();
    widget.api.stopPlaying(widget.disc).catchError((_) {});
    _osdTimer?.cancel();
    _volumeTimer?.cancel();
    if (_rememberVolume) PlayerPrefs.setVolume(_volume);
    FocusManager.instance.removeListener(_keepFocus);
    _hide?.cancel();
    _spinnerDelay?.cancel();
    _skipTimer?.cancel();
    _tvHide?.cancel();
    _seekFlashTimer?.cancel();
    _popupWait?.cancel();
    _statsTimer?.cancel();
    if (devEnv['BEAMDISC_STATS'] == '1') SchedulerBinding.instance.removeTimingsCallback(_countFrames);
    // The next disc's player keeps the window as it is.
    if (!_handingOff) {
      AppWindow.applySetting();
      AppWindow.restoreSize();
      _leaveAndroidPlayer();
      AppWindow.restoreRefresh();
    }
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    _keys.dispose();
    _controlsScope.dispose();
    _tvTransportScope.dispose();
    _tvSideScope.dispose();
    _tvPlayFocus.dispose();
    _tvTimelineFocus.dispose();
    _tvCheckedFocus.dispose();
    for (final n in _tvRowFocus.values) {
      n.dispose();
    }
    super.dispose();
  }

  // ---- UI -------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    _checkSkip();
    return PopScope(
      canPop: _canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBlockedPop();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _keys,
          autofocus: true,
          onKeyEvent: _onKey,
          child: Stack(fit: StackFit.expand, children: [
            switch (_ui) {
              UiMode.tv => _buildTv(),
              UiMode.desktop => _buildDesktop(),
              _ => _buildMobile(),
            },
            _osdSign(),
            if (Platform.isAndroid) _volumeIndicator(),
            if (_fastPending)
              const ColoredBox(
                color: Colors.black,
                child: Center(child: CircularProgressIndicator(color: Colors.white70)),
              ),
          ]),
        ),
      ),
    );
  }

  /// Back: on a phone it leaves the player at once (to the shelf, upright
  /// again); with a remote it first shows the controls (or closes a TV
  /// panel), then leaves.
  bool get _canPop => switch (_ui) {
        UiMode.tv => _tvPanel == _TvPanel.none && _controls,
        UiMode.mobile => true,
        _ => _controls,
      };

  /// A button that leaves the player (Eject, the back arrow, "Back to the
  /// shelf"): it leaves at once. Back keys go through [_canPop] instead;
  /// a button on screen is already visible, and in a window the bar never
  /// hides, so asking it to "show the controls first" made Eject do
  /// nothing when clicked more than 3 s after the mouse last moved.
  void _leave() => Navigator.of(context).pop();

  void _onBlockedPop() {
    if (_ui == UiMode.tv) {
      _tvBack();
    } else {
      _showControls();
    }
  }

  /// The picture, with mouse/touch going to disc menus.
  Widget _picture(
      {required void Function(Offset, Size) onTap,
      VoidCallback? onDoubleTap,
      GestureTapDownCallback? onDoubleTapDown,
      GestureLongPressStartCallback? onLongPressStart,
      GestureLongPressMoveUpdateCallback? onLongPressMoveUpdate,
      GestureLongPressEndCallback? onLongPressEnd}) {
    return LayoutBuilder(builder: (context, c) {
      final box = Size(c.maxWidth, c.maxHeight);
      if (box != _pictureBox) {
        _pictureBox = box;
        // The player bar came or went: the window fits around it.
        _fitWindow();
      }
      return MouseRegion(
        cursor: _menu
            ? (_overButton ? SystemMouseCursors.click : MouseCursor.defer)
            : _controls ? MouseCursor.defer : SystemMouseCursors.none,
        onHover: (e) => _hover(e.localPosition, box),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (e) => onTap(e.localPosition, box),
          onDoubleTapDown: onDoubleTapDown,
          onDoubleTap: onDoubleTap,
          child: _quickHold(
            onLongPressStart: onLongPressStart,
            onLongPressMoveUpdate: onLongPressMoveUpdate,
            onLongPressEnd: onLongPressEnd,
            child: Video(
              controller: _video,
              controls: NoVideoControls,
              fill: Colors.black,
              // mpv draws subtitles and menu highlights (see _start).
              subtitleViewConfiguration: const SubtitleViewConfiguration(visible: false),
            ),
          ),
        ),
      );
    });
  }

  /// A hold that registers after a quarter of a second rather than
  /// Flutter's usual half: steering a disc menu should feel immediate.
  Widget _quickHold(
      {required Widget child,
      GestureLongPressStartCallback? onLongPressStart,
      GestureLongPressMoveUpdateCallback? onLongPressMoveUpdate,
      GestureLongPressEndCallback? onLongPressEnd}) {
    if (onLongPressStart == null) return child;
    return RawGestureDetector(
      gestures: {
        LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
          () => LongPressGestureRecognizer(duration: const Duration(milliseconds: 250)),
          (r) => r
            ..onLongPressStart = onLongPressStart
            ..onLongPressMoveUpdate = onLongPressMoveUpdate
            ..onLongPressEnd = onLongPressEnd,
        ),
      },
      child: child,
    );
  }

  Widget _spinner() => const IgnorePointer(child: Center(child: CircularProgressIndicator()));

  Widget _fade({required Widget child, required Alignment align, bool? visible}) {
    final v = visible ?? _controls;
    return Align(
      alignment: align,
      child: IgnorePointer(
        ignoring: !v,
        child: AnimatedOpacity(opacity: v ? 1 : 0, duration: const Duration(milliseconds: 200), child: child),
      ),
    );
  }

  Widget _picker<T>({
    required IconData icon,
    required String tooltip,
    required List<T> items,
    required String Function(T) label,
    required bool Function(T) selected,
    required void Function(T) onSelected,
    double iconSize = 24,
    Color color = Colors.white,
  }) =>
      PopupMenuButton<T>(
        tooltip: tooltip,
        enabled: items.length > 1,
        iconSize: iconSize,
        icon: Icon(icon, color: items.length > 1 ? color : color.withValues(alpha: 0.25)),
        onSelected: onSelected,
        itemBuilder: (_) => [
          for (final t in items) CheckedPopupMenuItem<T>(value: t, checked: selected(t), child: Text(label(t))),
        ],
      );

  Widget _titlePicker({double iconSize = 24, Color color = Colors.white}) => _picker<_Title>(
        icon: Icons.movie_filter_outlined,
        tooltip: 'Titles',
        items: _titles,
        label: (t) => t.name,
        selected: (t) => t.id == _title,
        onSelected: (t) => _playTitle(t.id),
        iconSize: iconSize,
        color: color,
      );

  Widget _audioPicker({double iconSize = 24, Color color = Colors.white}) => _picker<TrackChoice>(
        icon: Icons.audiotrack_outlined,
        tooltip: 'Audio',
        items: _audioTracks,
        label: _audioLabel,
        selected: _audioSelected,
        onSelected: _pickAudio,
        iconSize: iconSize,
        color: color,
      );

  Widget _subPicker({double iconSize = 24, Color color = Colors.white}) => _picker<TrackChoice>(
        icon: Icons.subtitles_outlined,
        tooltip: 'Subtitles',
        items: _subTracks,
        label: _subLabel,
        selected: _subSelected,
        onSelected: _pickSubtitle,
        iconSize: iconSize,
        color: color,
      );

  Widget _timeline({double height = 28, double thickness = 4, double tagScale = 1, FocusNode? focusNode}) =>
      ChapterTimeline(
        position: _pos,
        duration: _dur,
        chapters: _chapterStarts,
        onSeek: _seekTo,
        height: height,
        thickness: thickness,
        tagScale: tagScale,
        focusNode: focusNode,
      );

  Widget _errorBanner() => Center(
        child: Container(
          margin: const EdgeInsets.all(32),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(12)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline, color: Colors.redAccent, size: 40),
            const SizedBox(height: 12),
            Text("This disc couldn't be played.\n$_fatal",
                textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: _leave, child: const Text('Back to the shelf')),
          ]),
        ),
      );

  String get _chapterText => _chapters > 0 ? 'Chapter ${_chapter + 1} of $_chapters' : '';

  String _fmt(Duration d) => ChapterTimeline.formatTime(d);
}
