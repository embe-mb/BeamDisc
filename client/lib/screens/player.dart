import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' show max;
import 'dart:ui' show AppExitResponse, ImageFilter;

import 'package:flutter/gestures.dart' show LongPressGestureRecognizer, PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../android_video.dart';
import '../api.dart';
import '../converted.dart';
import '../dev_env.dart';
import '../disc_loader.dart';
import '../refresh_match.dart';
import '../settings.dart';
import '../tracks.dart';
import '../widgets/chapter_timeline.dart';
import '../widgets/loading_disc.dart';
import '../linux_memory.dart';
import '../picture_quality.dart';
import '../stalls.dart';
import '../window.dart';

part 'player_mobile.dart';
part 'player_desktop.dart';
part 'player_tv.dart';
part 'player_convert.dart';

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
  final _memory = LinuxMemory();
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
  final _stalls = StallGuard();
  bool _seeking = false; // the first picture after a jump isn't there yet
  bool _stuck = false; // see _moved
  bool get _wantSpinner =>
      (!_voConfigured || _waitingForData || _switching || ((_seeking || _stuck) && !_menu)) && _fatal == null;

  Timer? _stuckTimer;

  /// The position changed. A Blu-ray's program can take a while between two
  /// titles, with a black picture and nothing else to tell by: when it should
  /// be playing and the position stands still, that's loading too. (Not on a
  /// DVD: its warnings can be still pictures.)
  void _moved() {
    if (!_isBluray) return;
    _stuckTimer?.cancel();
    if (_stuck) {
      _stuck = false;
      _updateSpinner();
    }
    _stuckTimer = Timer(const Duration(milliseconds: 1500), () {
      if (!mounted || !_playing) return;
      _stuck = true;
      _updateSpinner();
    });
  }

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
  double? _swiped; // how far up (-) or down (+) the finger has swiped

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
  bool _skipSettled = false; // see _settleSkip
  Timer? _skipSettle;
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

  bool get _isBluray => widget.disc.kind.isBluray;

  // A lower quality (player_convert.dart): what the server can do, the
  // conversion playing (null: the disc itself), and the playlist it's of.
  ConvertAbility? _ability;
  Conversion? _conversion;
  int? _playlist;
  bool _askingQuality = false;
  bool _switching = false;
  bool _lost = false; // the conversion couldn't be played
  final _speed = SpeedMeter();
  Timer? _speedTimer;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_keepFocus);
    // The controls start shown: start their hide timer too, or the first
    // tap would hide controls the user can't see over a dark opening.
    WidgetsBinding.instance.addPostFrameCallback((_) => _showControls());
    _enterAndroidPlayer();
    _lifecycle; // starts listening
    if (Platform.isAndroid) _androidWindow.setMethodCallHandler(_onAndroidCall);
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
    // The languages a disc is told when it asks (Settings › Playback). They
    // don't pick tracks here: that stays with the disc and the viewer.
    for (final (kind, l) in [
      ('audio', await LanguagePrefs.audio()),
      ('sub', await LanguagePrefs.subtitles()),
      ('menu', await LanguagePrefs.menus()),
    ]) {
      await _mpv.setProperty('dvd-$kind-lang', l.dvd);
      await _mpv.setProperty('bluray-$kind-lang', l.bluray);
    }
    // Reading a disc starts with many short look-ups all over it. Asking for
    // small pieces first keeps those on one connection, which saves seconds
    // over the internet. (Windows connects another way and ignores this.)
    await _mpv.setProperty('stream-lavf-o', 'initial_request_size=131072,short_seek_size=131072');
    // Play the disc with its menus, like putting it in a player.
    await _mpv.setProperty('disc-menu', 'yes');
    // Blu-ray Java menus run on the Java that comes with BeamDisc, never on
    // another one while it's there: it's known to keep a disc's program in
    // its sandbox.
    final java = _isBluray ? await bundledJava() : null;
    if (java != null) await _mpv.setProperty('bluray-java-home', java);
    // media_kit draws text subtitles itself and turns mpv's off. A DVD's
    // menu highlights and its subtitles are pictures that only mpv draws,
    // so mpv draws them all (media_kit's own layer is off, see build()).
    await _mpv.setProperty('sub-visibility', 'yes');
    // Subtitles start only when the disc turns them on or the user picks
    // some. media_kit asks mpv to fall back on any subtitle it finds, and on
    // a DVD that was whichever stream turned up first: a language nobody
    // chose, or the closed captions hidden in the video.
    await _mpv.setProperty('subs-fallback', 'no');
    // On Linux a decoded picture is often copied back from the graphics chip.
    // For 4K that takes so long that the sound ran dry and the picture fell
    // behind, so it gets a thread of its own. A few pictures in reserve are
    // enough, and each 4K one takes about 25 MB.
    if (Platform.isLinux) {
      await _mpv.setProperty('vd-queue-enable', 'yes');
      await _mpv.setProperty('vd-queue-max-samples', '4');
    }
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
    await _setUpQuality();
    // Subtitle look from Settings. The colour is never applied to menus
    // (mpv leaves them alone); size and height are reset while one is up.
    final subColor = (await SubtitlePrefs.color()).mpv;
    if (subColor != null) await _mpv.setProperty('sub-image-color', subColor);
    _subScale = await SubtitlePrefs.scale();
    _subRaise = await SubtitlePrefs.raise();
    await _applySubLayout(menu: false);
    _skipEnabled = await PlayerPrefs.skipButton();
    // On Android the volume is the system's (see MainActivity.kt): the
    // player itself stays at full.
    _rememberVolume = !Platform.isAndroid && await PlayerPrefs.rememberVolume();
    if (_rememberVolume) await _mpv.setProperty('volume', (await PlayerPrefs.volume()).toStringAsFixed(0));
    final structure = widget.api.structure(widget.disc);
    structure.then((s) {
      _set(() => _structure = s);
      _applyDeclaredAspect();
      _applyZoom();
      // Games and galleries kept in titles: their buttons work like a menu's.
      final buttons = s?.buttonTitles ?? '';
      if (mounted && buttons.isNotEmpty) _mpv.setProperty('dvd-button-titles', buttons);
    });
    if (_isBluray) {
      widget.api.convertAbility().then((a) async {
        final uhd = widget.disc.kind == DiscKind.uhd || (await structure)?.lines == '2160p';
        if (a == null || (uhd && !a.uhd) || !mounted) return;
        _set(() => _ability = a);
        _speedTimer = Timer.periodic(const Duration(seconds: 1), (_) => _measureSpeed());
      });
    }
    // Developer aid: BEAMDISC_QUALITY=20:4,50:0 picks 4 Mbit/s after 20 s and
    // the original after 50 (-1: Top menu, -2: a converted film's first
    // subtitles, -3: none).
    for (final step in (devEnv['BEAMDISC_QUALITY'] ?? '').split(',')) {
      final [at, rate] = step.contains(':') ? [for (final n in step.split(':')) int.tryParse(n)] : [null, null];
      if (at == null || rate == null) continue;
      Timer(Duration(seconds: at), () {
        if (rate == -1) {
          _menuCall('menu');
        } else if (rate < 0) {
          final t = rate == -3 ? const TrackChoice('no', 'Off') : _conversion?.choices('sub').firstOrNull;
          if (t != null) _pickSubtitle(t);
        } else {
          _pickQuality(rate == 0 ? null : rate);
        }
      });
    }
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
      final over = menu && _programme ? _dur : null;
      _set(() {
        _popupOver = over;
        _closeAsked = null;
        _popupOpen = over != null && _popupAsked.elapsed < const Duration(seconds: 5) && _popupAsked.isRunning;
        _menu = menu;
        _steering = _steered = false;
      });
      _updateSpinner();
      _maybeOfferNext();
      _applyDeclaredAspect();
      _applyZoom();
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
    await _watch('disc-menu-call-allowed', (v) async {
      _set(() => _menuCallAllowed = v != 'no');
      _settleSkip();
    });
    await _watch('disc-menus-failed', (v) async => _menusFailed = v == 'yes');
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
      if (_videoSize.width > 1920) _large = true;
      _fitWindow();
    });
    await _watch('video-params/dh', (v) async {
      _videoSize = Size(_videoSize.width, double.tryParse(v) ?? 0);
      _outputChanged();
      _applyZoom();
      _fitWindow();
    });
    await _watch('video-params/aspect', (v) async {
      final a = double.tryParse(v);
      if (a != null && a > 0) _set(() => _aspect = a);
      _outputChanged();
    });
    await _watch('disc-angles', (v) async => _conversion != null ? null : _set(() => _angles = int.tryParse(v) ?? 1));
    await _watch('disc-angle', (v) async => _set(() => _angle = int.tryParse(v) ?? 1));
    // A conversion has no chapters or titles of its own: the server told them.
    await _watch('chapter', (v) async => _conversion != null ? null : _set(() => _chapter = int.tryParse(v) ?? -1));
    await _watch('chapters', (v) async => _conversion != null ? null : _set(() => _chapters = int.tryParse(v) ?? 0));
    await _watch('chapter-list', (v) async => _conversion != null ? null : _set(() => _chapterStarts = _parseChapters(v)));
    await _watch('current-edition', (v) async {
      _memory.titleChanged();
      if (_conversion != null) return;
      _maybeOfferNext(); // before the title changes: was the film at its end?
      _set(() => _title = int.tryParse(v) ?? -1);
      _findPlaylist();
      _settleSkip();
      _applyDeclaredAspect();
      _applyZoom();
    });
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
        if (!_fastPending) _restoreTracks();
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
      _moved();
      _keepDrawing();
      _keepAwake(_playing);
    });
    await _watch('time-pos', (v) async {
      final t = double.tryParse(v);
      if (t != null) _moveTo(Duration(milliseconds: (t * 1000).round()));
      _moved();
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
    await _watch('seeking', (v) async {
      _stalls.seeked(DateTime.now());
      _seeking = v == 'yes';
      _updateSpinner();
    });
    await _watch('paused-for-cache', (v) async {
      final waited = _waitingForData;
      _waitingForData = v == 'yes';
      _updateSpinner();
      if (_waitingForData == waited || !mounted) return;
      if (_waitingForData) {
        final stall = _stalls.stalled(DateTime.now(), inFilm: (_programme || _playingClass == TitleClass.main) && !_fastPending);
        if (stall.tell) _tellSlow();
        if (stall.wait != StallGuard.normalWait) await _mpv.setProperty('cache-pause-wait', '${stall.wait}');
      } else {
        _stalls.resumed(DateTime.now());
        await _mpv.setProperty('cache-pause-wait', '${StallGuard.normalWait}');
      }
    });
    await _watch('idle-active', (v) async {
      if (!mounted || _closing) return; // the player is closing: mpv stops, as it should
      if (v == 'no') {
        _sawActive = true;
      } else if (v == 'yes' && _sawActive) {
        // mpv went idle after starting the disc: it couldn't go on.
        if (_conversion != null) return _conversionLost();
        _keepAwake(false);
        _set(() => _fatal = _lastError ?? 'The disc stopped unexpectedly.');
        _updateSpinner();
        widget.api.report('error', 'playback',
            'Playback of "${widget.disc.title}" stopped at ${_fmt(_pos)}: $_fatal', disc: widget.disc);
      }
    });
    if (widget.fastPlay) await _mpv.setProperty('mute', 'yes');
    // A Java disc's own program would keep running behind the film and take
    // over again: it isn't started.
    if (_filmAlone) {
      if (!mounted) return;
      await _mpv.setProperty('disc-menu', 'no');
    }
    await _watch('eof-reached', (v) async {
      if (v != 'yes' || !_filmAlone || _fastPending) return;
      _conversion != null ? _conversionEnded() : _filmEnded();
    });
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
    _send(() => widget.api.setWatched(widget.disc, true));
  }

  // Positions and the watched mark replace each other on the server, so
  // they're sent one at a time, in the order they happened.
  Future<void> _sending = Future.value();
  void _send(Future<DiscMeta> Function() request) {
    _sending = _sending.then((_) => request()).then<void>((_) {}, onError: (_) {});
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

  /// While the disc plays, keep the screen on, and on Android hold the
  /// device's audio: other apps pause, and Android says when a call comes in
  /// or the headphones are unplugged (see [_onAndroidCall]). media_kit's own
  /// screen lock follows its playback state, which discs don't set.
  void _keepAwake(bool on) {
    if (on == _awake) return;
    _awake = on;
    WakelockPlus.toggle(enable: on).catchError((_) {});
    // A pause Android asked for keeps the audio claimed, to hear when it may
    // play again.
    if (Platform.isAndroid && (on || !_pausedByAndroid)) {
      _androidWindow.invokeMethod<void>('playing', on).catchError((_) {});
    }
  }

  /// An interruption that paused the disc no longer matters: the audio it
  /// kept is given back.
  void _releaseAudio() {
    if (!_pausedByAndroid) return;
    _pausedByAndroid = false;
    _androidWindow.invokeMethod<void>('playing', false).catchError((_) {});
  }

  bool _awake = false;
  bool _pausedByAndroid = false;

  /// Android interrupts: "pause" for a while (a call), "stop" (headphones or
  /// a Bluetooth speaker went away, another app plays), "resume" when the
  /// interruption that paused the disc is over.
  Future<void> _onAndroidCall(MethodCall call) async {
    if (!mounted || call.method != 'audio') return;
    switch (call.arguments) {
      case 'pause' when _playing:
        _pausedByAndroid = true;
        await _mpv.setProperty('pause', 'yes');
      case 'stop':
        _pausedByAndroid = false;
        if (_playing) await _mpv.setProperty('pause', 'yes');
      case 'resume' when _pausedByAndroid:
        _pausedByAndroid = false;
        await _mpv.setProperty('pause', 'no');
    }
  }

  /// Android: another app or the home screen took over. A film nobody can
  /// see pauses, and waits paused for the user to come back.
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(onPause: () {
    if (!Platform.isAndroid) return;
    _releaseAudio();
    _saveResume(leaving: true);
    if (_playing) _mpv.setProperty('pause', 'yes');
  }, onExitRequested: () async {
    // The window is closing. Stop the disc first: that removes the files its
    // menu program had unpacked. Never hold up closing for long.
    _closing = true;
    _saveResume(leaving: true);
    try {
      await Future.wait([
        _sending,
        if (_conversion != null) widget.api.endConversion(_conversion!.id).catchError((_) {}),
        _mpv.command(['stop']).then((_) =>
            waitForProperty(_mpv, 'bluray-open', (v) => v != 'yes', const Duration(seconds: 3), orMissing: true)),
      ]).timeout(const Duration(seconds: 3));
    } catch (_) {}
    return AppExitResponse.exit;
  });

  bool _closing = false;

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
    final television = await androidIsTelevision();
    if (prefer == null && television && !await VideoPrefs.matchRefresh()) return;
    try {
      final list = await _androidWindow.invokeMethod<List<Object?>>('displayModes') ?? const [];
      final modes = [
        for (final m in list)
          if (m is List && m.length == 2 && m[0] is int && m[1] is num) (m[0] as int, (m[1] as num).toDouble())
      ];
      final id = pickAndroidMode(fps: fps, modes: modes, prefer: prefer, television: television);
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

  /// How a DVD's picture is enlarged (picture_quality.dart). A Blu-ray's is
  /// already about as large as the screen.
  PictureQuality _quality = PictureQuality.standard;
  Timer? _outputTimer;

  Future<void> _setUpQuality() async {
    if (widget.disc.kind != DiscKind.dvdVideo) return;
    final q = await QualityPrefs.dvd();
    if (q == PictureQuality.standard || !mounted) return;
    try {
      await _video.platform.future.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      return;
    }
    for (final o in qualityOptions(q).entries) {
      await _mpv.setProperty(o.key, o.value);
    }
    if (q == PictureQuality.best) {
      final f = await neuralScaler();
      if (f != null) await _runNeural(f);
    }
    _quality = q;
    await _sizeOutput();
  }

  Timer? _keepUpTimer;

  /// Use the neural scaler ([file]) where the graphics chip keeps up with it,
  /// and go on without it rather than stutter where it doesn't.
  Future<void> _runNeural(String file) async {
    final g = NeuralGovernor(await QualityPrefs.neuralLimit());
    Future<void> apply() => g.on
        ? _mpv.command(['change-list', 'glsl-shaders', 'append', file])
        : _mpv.setProperty('glsl-shaders', '');
    if (g.on) await apply();
    if (!mounted) return;
    var busy = false;
    _keepUpTimer = Timer.periodic(const Duration(seconds: 1), (t) async {
      if (busy) return;
      busy = true;
      try {
        if (_menu ||
            _fastPending ||
            await _mpv.getProperty('pause') == 'yes' ||
            await _mpv.getProperty('paused-for-cache') == 'yes' ||
            await _mpv.getProperty('seeking') == 'yes') {
          return g.reset();
        }
        final drops = int.tryParse(await _mpv.getProperty('frame-drop-count')) ?? 0;
        final fps = double.tryParse(await _mpv.getProperty('estimated-vf-fps')) ?? 0;
        if (!mounted || !t.isActive) return;
        switch (g.tick(drops, fps)) {
          case NeuralStep.none:
            break;
          case NeuralStep.turnOff || NeuralStep.turnOn:
            await apply();
          case NeuralStep.remember:
            await QualityPrefs.setNeuralLimit(g.limit!);
        }
      } finally {
        busy = false;
      }
    });
  }

  /// On a computer the picture is drawn at the size media_kit is given here
  /// and then stretched to its place in the window. (Android draws straight
  /// to the screen.)
  Future<void> _sizeOutput() async {
    if (Platform.isAndroid || !mounted) return;
    final c = _video.notifier.value;
    final size = (_quality.atScreenSize || _large) && !_videoSize.isEmpty
        ? screenPixels(_pictureBox, MediaQuery.of(context).devicePixelRatio, _shownAspect)
        : null;
    final s = size ?? (_zoomed ? _shownSize : null);
    if (s == null) {
      await c?.setSize();
    } else {
      await c?.setSize(width: s.width.round(), height: s.height.round());
    }
  }

  /// The picture's place or shape changed. While a window is being dragged
  /// larger that's many times a second: once it has settled is enough.
  void _outputChanged() {
    if (!(_quality.atScreenSize || _large) || Platform.isAndroid) return;
    _outputTimer?.cancel();
    _outputTimer = Timer(const Duration(milliseconds: 120), _sizeOutput);
  }

  /// The video's own display size (a 4:3 DVD 640x480, 16:9 853x480).
  Size _videoSize = Size.zero;

  /// The disc has shown a 4K picture: drawing it larger than its place in the
  /// window would be four times the work on an HD screen, for nothing. (Its
  /// menus may be HD: once set, this stays.)
  bool _large = false;

  /// The picture's shape on screen: the zoom cuts a 4:3 one down to 16:9.
  Size get _shownSize => _zoomed ? Size(_videoSize.width, _videoSize.height * 3 / 4) : _videoSize;
  double get _shownAspect => _zoomed ? _aspect * 4 / 3 : _aspect;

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
      if (!mounted || _fullscreen || _shownSize.width < 16 || _shownSize.height < 16) return;
      if (_pictureBox.isEmpty) return;
      final view = View.of(context);
      final dpr = MediaQuery.of(context).devicePixelRatio; // includes the interface size
      final extraW = (view.physicalSize.width - _pictureBox.width * dpr).round().clamp(0, 20000);
      final extraH = (view.physicalSize.height - _pictureBox.height * dpr).round().clamp(0, 20000);
      final key = '${_shownSize.width.round()}x${_shownSize.height.round()}+${extraW}x$extraH';
      if (key == _fittedFor) return;
      _fittedFor = key;
      AppWindow.fitVideo(_shownSize.width.round(), _shownSize.height.round(), extraW, extraH);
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
      // Gone since the list was read.
      if (_filmAlone) _leaveNow();
      return;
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
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(_filmAlone ? 'Back to the shelf' : 'Return to the disc menu')),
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
    } else if (_filmAlone) {
      _leaveNow();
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
    _checkConversion();
    widget.api
        .reportPlaying(widget.disc, pos: _pos.inSeconds, dur: _dur.inSeconds, paused: !_playing)
        .catchError((_) {});
  }

  /// Save where the user is in the main film (not menus, warnings or
  /// extras), at most every 15 s while playing and once more on leaving.
  void _saveResume({bool leaving = false}) {
    if (_menu || _fastPending || _playingClass != TitleClass.main || _title < 0) return;
    if (_dur.inSeconds <= 0) return;
    // The first minute isn't worth resuming; the end is "watched".
    if (_pos < const Duration(minutes: 1) || _pastTheEnd) return;
    final r = ResumePoint(_title, Duration(seconds: _pos.inSeconds), Duration(seconds: _dur.inSeconds),
        audio: _wantAudio ?? _audioStream, sub: _wantSub ?? _subStream);
    final last = _lastSaved;
    if (!leaving && last != null && last.title == r.title && last.audio == r.audio && last.sub == r.sub && (last.position - r.position).abs() < const Duration(seconds: 10)) {
      return;
    }
    _lastSaved = r;
    // Back in the film after its end (a skip that went too far, or watching
    // it again): it can be marked watched again later.
    _markedWatched = false;
    _send(() => widget.api.setResume(widget.disc, r));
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
      if (!await waitForProperty(_mpv, 'editions', (v) => (int.tryParse(v) ?? 0) > 0, const Duration(minutes: 4),
          cancelled: () => gone() || _fatal != null)) {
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
      // few times. Over a slow connection a jump takes a while, and asking
      // again starts it over, so each try gets longer.
      for (var i = 0; i < 4 && !ok && !gone(); i++) {
        await _mpv.setProperty('edition', '$target');
        ok = await waitForProperty(_mpv, 'current-edition', (v) => v == '$target', Duration(seconds: 5 * (i + 1)),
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
      if (ok && resume != null && mounted) {
        _wantAudio = resume.audio;
        _wantSub = resume.sub;
        await _restoreTracks();
      }
    } finally {
      if (mounted) {
        await _mpv.setProperty('mute', 'no');
        _set(() {
          _fastPending = false;
          _wentToFilm = ok;
        });
        if (!ok && _fatal == null) _toast("Couldn't go straight to the film, so the disc plays from the start.");
      }
    }
  }

  // ---- the tracks that were on, kept with the resume point --------------------

  /// What Resume still has to bring back (see [ResumePoint.audio]).
  int? _wantAudio, _wantSub;
  Timer? _restoreEnd;
  int _restoreTries = 0;

  /// The stream of the sound that's on, and of the subtitles (0: off). Null
  /// when not known: closed captions have none of their own.
  int? get _audioStream => _conversion == null ? _playingPid('audio') : _conversion!.playingAudio;
  int? get _subStream {
    if (_subsOff || _sid == 'no') return 0;
    final c = _conversion;
    if (c != null) return c.playingSub ?? 0;
    return _mpvTracks.any((t) => t['type'] == 'sub' && t['selected'] == true && t['codec'] == 'eia_608')
        ? null
        : _playingPid('sub');
  }

  /// Bring back the tracks from the resume point. A DVD's subtitles are only
  /// listed once some have come by, and a disc can pick its own tracks just
  /// after a jump: so it's looked at again with each change of the list, for a
  /// little while.
  Future<void> _restoreTracks() async {
    if (_wantAudio == null && _wantSub == null) return;
    _restoreEnd ??= Timer(const Duration(seconds: 30), () => _wantAudio = _wantSub = null);
    if (_conversion != null || _switching || _menu || _restoreTries > 20) return;
    final sub = _wantSub;
    for (final (type, option, want) in [('audio', 'aid', _wantAudio), ('sub', 'sid', sub == 0 ? null : sub)]) {
      if (want == null || _playingPid(type) == want) continue;
      final id = await _trackFor(type, want);
      if (id == null || !mounted || (type == 'audio' ? _wantAudio : _wantSub) != want) continue;
      _restoreTries++;
      if (type == 'sub') _subsOff = false;
      await _mpv.setProperty(option, id);
    }
    if (sub == 0 && !_subsOff && mounted) {
      _set(() => _subsOff = true);
      await _mpv.setProperty('sid', 'no');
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
    final ok = await skipToDvdMenu(_mpv, cancelled: () => !mounted || _fatal != null);
    _set(() => _jumpedToMenu = ok);
    if (ok || !mounted || _fatal != null) return;
    _toast("This disc doesn't allow skipping to its menu, so it plays from the start.");
  }

  /// Follow the playback position. mpv reports it for every picture, up to
  /// 60 times a second, and redrawing the whole player each time took time
  /// a slow TV stick needs for the video: redraw when the clock or the
  /// timeline would visibly move.
  void _moveTo(Duration pos) {
    _pos = pos;
    final c = _conversion;
    if (c != null && c.chapterAt(pos) != _chapter) _set(() => _chapter = c.chapterAt(pos));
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

  void _toast(String text, [Duration duration = const Duration(seconds: 4), SnackBarAction? action]) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(text, style: TextStyle(fontSize: _ui == UiMode.tv ? 20 : null)),
        behavior: SnackBarBehavior.floating,
        duration: duration,
        action: action,
        persist: false,
        width: _ui == UiMode.mobile ? null : 480,
      ));
  }

  // ---- disc commands --------------------------------------------------------

  void _nav(String action, [Offset? at]) {
    if (action == 'popup') {
      _popupAsked
        ..reset()
        ..start();
      if (_menu) _popupOpen = !_popupOpen;
    }
    _mpv.command([
      'discnav',
      action,
      if (at != null) ...[at.dx.toStringAsFixed(4), at.dy.toStringAsFixed(4)],
    ]);
  }

  void _togglePause() => _mpv.command(['cycle', 'pause']);
  void _chapterStep(int d) {
    if (_conversion == null) {
      _mpv.command(['add', 'chapter', '$d']);
      return;
    }
    if (_chapterStarts.isEmpty) return;
    // Back: to this chapter's start first, unless it has only just begun.
    var to = _chapter + d;
    if (d < 0 && _chapter >= 0 && _pos - _chapterStarts[_chapter] > const Duration(seconds: 3)) to++;
    if (to < _chapterStarts.length) _goToChapter(max(0, to));
  }

  void _seek(int seconds) => _mpv.command(['seek', '$seconds', 'relative']);
  void _seekTo(Duration t) => _mpv.command(['seek', (t.inMilliseconds / 1000).toStringAsFixed(3), 'absolute']);
  void _goToChapter(int i) => _conversion == null ? _mpv.setProperty('chapter', '$i') : _seekTo(_chapterStarts[i]);
  void _setVolume(double v) {
    _mpv.setProperty('volume', v.clamp(0, 130).toStringAsFixed(0));
  }

  void _toggleMute() => _mpv.command(['cycle', 'mute']);

  /// Subtitle size and height from Settings, during the film only: a menu's
  /// buttons are subtitle pictures too and must stay where the disc put them.
  Future<void> _applySubLayout({required bool menu}) async {
    await _mpv.setProperty('sub-scale', menu ? '1' : _subScale.toStringAsFixed(2));
    await _mpv.setProperty('sub-pos', menu ? '100' : '${100 - _subRaise}');
  }

  void _pickSubtitle(TrackChoice t) {
    _wantSub = null;
    _subsOff = t.id == 'no';
    // While a menu is up, "off" waits: the menu needs its highlights.
    if (_subsOff && _menu) return;
    final c = _conversion;
    if (c != null && !_subsOff) {
      // Only one is sent along: another one needs a new start.
      if (t.id != '${c.playingSub}') {
        _convert(c.rate, sub: int.parse(t.id));
      } else {
        _mpv.setProperty('sid', '1');
      }
      return;
    }
    _mpv.setProperty('sid', t.id);
  }

  void _pickAudio(TrackChoice t) {
    _wantAudio = null;
    final c = _conversion;
    if (c == null) {
      _mpv.setProperty('aid', t.id);
    } else if (t.id != '${c.playingAudio}') {
      _convert(c.rate, audio: int.parse(t.id));
    }
  }

  // Camera angles: how many the playing title has, and which one is on.
  int _angles = 1;
  int _angle = 1;

  /// Only where there is something to pick: not on a menu.
  bool get _hasAngles => _angles > 1 && !_menu;

  void _pickAngle(int a) => _mpv.setProperty('disc-angle', '$a');

  // Zoom: a DVD can declare that a title is a widescreen film inside a 4:3
  // picture, with black bars above and below. On a wide screen it would have
  // bars all around, so its 16:9 middle is shown.
  bool _zoomed = false;
  String _zoomFor = ''; // the crop and picture size last applied

  bool get _wantsZoom => !_menu && (_declared?.letterbox ?? false);

  Future<void> _applyZoom() async {
    var crop = '';
    if (_wantsZoom) {
      final w = int.tryParse(await _mpv.getProperty('video-params/w')) ?? 0;
      final h = int.tryParse(await _mpv.getProperty('video-params/h')) ?? 0;
      // No picture yet: its size, once known, brings this back.
      if (w < 16 || h < 16 || _videoSize.isEmpty || !mounted || !_wantsZoom) return;
      crop = zoomCrop(w, h);
    }
    final key = crop.isEmpty ? '' : '$crop $_videoSize';
    if (key == _zoomFor) return;
    _zoomFor = key;
    _set(() => _zoomed = crop.isNotEmpty);
    await _mpv.setProperty('video-crop', crop);
    // Unless told otherwise, the picture is drawn at the uncut one's size.
    await _sizeOutput();
    _fitWindow();
  }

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
      _conversion?.choices('audio') ?? buildTrackChoices(type: 'audio', mpvTracks: _mpvTracks, declared: _declared?.audio);
  List<TrackChoice> get _subTracks => [
        const TrackChoice('no', 'Off'),
        ...?_conversion?.choices('sub'),
        if (_conversion == null) ...buildTrackChoices(
            type: 'sub', mpvTracks: _mpvTracks, declared: _declared?.subs, showClosedCaptions: _showClosedCaptions),
      ];
  bool _audioSelected(TrackChoice t) => t.id == (_conversion == null ? _aid : '${_conversion!.playingAudio}');
  bool _subSelected(TrackChoice t) => _subsOff || _sid == 'no'
      ? t.id == 'no'
      : t.id == (_conversion == null ? _sid : '${_conversion!.playingSub}');
  String _audioLabel(TrackChoice t) => t.label;

  /// On one line: "English · Dolby Digital 5.1".
  String _audioLine(TrackChoice t) => t.detail.isEmpty ? t.label : '${t.label} · ${t.detail}';
  String _subLabel(TrackChoice t) => t.label;

  /// What's playing: the main programme, an extra, a short clip or a menu
  /// loop (see disc_structure.dart). Null before anything plays.
  TitleClass? get _playingClass {
    if (_dur == Duration.zero) return null;
    final secs = _dur.inMilliseconds / 1000;
    final c = _structure?.classify(edition: _title, seconds: secs) ?? DiscStructure.byLength(secs);
    // A film short enough to count as an extra, gone to directly.
    final film = _structure?.mainTitle;
    if (_wentToFilm && c == TitleClass.extra && film != null && (film.seconds - secs).abs() <= 1.5) return TitleClass.main;
    return c;
  }

  /// Fast Play or Resume got to its title.
  bool _wentToFilm = false;

  /// Playback controls only for the programme, not menus or what plays
  /// around them.
  bool get _programme => isProgramme(
      menuActive: _menu, menuSeen: _menuSeen, playing: _playingClass, hasMenu: _structure?.hasMenu ?? true);

  // ---- skip button ----------------------------------------------------------

  /// What the disc plays before its menu (warnings, trailers, logos): not a
  /// menu, not the main programme, and the menu hasn't been reached yet.
  /// On a disc without a menu there's nowhere to skip to.
  bool get _skippable {
    final c = _playingClass;
    return (_structure?.hasMenu ?? true) &&
        _fatal == null && !_onMenu && !_menuSeen && !_jumpedToMenu && c != null && c != TitleClass.main;
  }

  /// The button is only there when it would work: not where the disc forbids
  /// skipping, nor on a disc with nothing to skip before its menu. (Trying to
  /// skip anyway shows the "not allowed" sign: see [_trySkip].)
  bool get _skipOffered => _skippable && _menuCallAllowed && _skipSettled && _structure?.skippable != false;

  bool get _skipVisible => _skipOffered && DateTime.now().isBefore(_skipUntil);

  /// The disc's permission can come a moment after the picture it's about:
  /// it has to hold this long before the button appears.
  void _settleSkip() {
    _skipSettled = false;
    _skipSettle?.cancel();
    if (!_menuCallAllowed) return;
    _skipSettle = Timer(const Duration(milliseconds: 700), () => _set(() => _skipSettled = true));
  }

  void _showSkip() {
    if (!_skipEnabled || !_skipOffered) return;
    _skipUntil = DateTime.now().add(const Duration(seconds: 10));
    _skipTimer?.cancel();
    _skipTimer = Timer(const Duration(seconds: 10), () => _set(() {}));
    _set(() {});
  }

  /// Called on every build: a new skippable title shows the button.
  void _checkSkip() {
    if (!_skipEnabled || !_skipOffered || _skipShownFor == _title) return;
    _skipShownFor = _title;
    WidgetsBinding.instance.addPostFrameCallback((_) => _showSkip());
  }

  /// The Skip button.
  Future<void> _skip() => _trySkip(quiet: true);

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

  /// Fast Play (and Resume) of a Blu-ray is the film and nothing else: no way
  /// to the disc's menus, and at its end the player closes. So is Authentic
  /// Play once a lower quality was chosen, until the player is left.
  bool get _filmAlone => _isBluray && (widget.fastPlay || _leftAuthentic);
  bool _leftAuthentic = false;

  /// The film that Fast Play opened by itself has ended.
  void _filmEnded() {
    _maybeOfferNext(); // the next disc of the set: it leaves when declined
    if (!_nextAsked) _leaveNow();
  }

  /// Leave, also with a track menu or the like open.
  void _leaveNow() {
    if (!mounted || _closing) return;
    final us = ModalRoute.of(context);
    Navigator.of(context)
      ..popUntil((r) => r == us)
      ..pop();
  }

  /// A disc menu asked for (Top menu, Root menu) where the disc forbids it:
  /// the "not allowed" sign instead of nothing happening.
  void _menuCall(String action) {
    if (_filmAlone) return _osd(Icons.block);
    if (_menusFailed) return _toast(_menuCantRun);
    if (!_menu && !_menuCallAllowed) return _osd(Icons.block);
    _nav(action);
  }

  static const _menuCantRun = "This disc's menu can't run on this device.";

  /// The disc has menus, but no Java to run them with.
  bool _menusFailed = false;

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
    return AnimatedOpacity(
      opacity: _skipVisible ? 1 : 0,
      duration: const Duration(milliseconds: 400),
      child: IgnorePointer(
        ignoring: !_skipVisible,
        child: Material(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8 * scale),
          child: InkWell(
            borderRadius: BorderRadius.circular(8 * scale),
            onTap: _skip,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 20 * scale, vertical: 12 * scale),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('Skip to menu',
                    style: TextStyle(
                        color: Colors.black,
                        fontSize: 16 * scale,
                        fontWeight: FontWeight.w600)),
                SizedBox(width: 6 * scale),
                _skipping
                    ? SizedBox(
                        width: 18 * scale,
                        height: 18 * scale,
                        child: const CircularProgressIndicator(strokeWidth: 2))
                    : Icon(Icons.skip_next, size: 22 * scale, color: Colors.black),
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
    if (_onTimeline) return; // until the finger lifts
    _hide = Timer(Duration(seconds: _ui == UiMode.mobile ? 4 : 3), () {
      // Keep the bar while the user is using it.
      if (!_controlsScope.hasFocus && mounted) setState(() => _controls = false);
    });
  }

  /// A finger (or the mouse button) is down on the timeline: the controls
  /// stay for as long as it is, then their time starts again.
  void _holdTimeline(bool down) {
    _onTimeline = down;
    if (!mounted) return;
    if (_ui == UiMode.tv) return _tvKeepOpen();
    _showControls();
  }

  bool _onTimeline = false;

  void _hideControls() {
    _hide?.cancel();
    _set(() => _controls = false);
    _keys.requestFocus();
  }

  // ---- input ----------------------------------------------------------------

  /// How long the film is that the disc's menu opened over.
  Duration? _popupOver;

  /// A Blu-ray's pop-up menu, or a panel of it, is open over the film (and
  /// not a menu the disc has gone to).
  bool get _overFilm => _isBluray && _menu && _popupOver != null && _popupOver == _dur;

  /// The pop-up menu was asked for and is open. A disc can also show just its
  /// time bar over the film (when playback stops to load, say): that counts as
  /// a menu too, but Pop-up opens the menu from there.
  bool _popupOpen = false;
  final _popupAsked = Stopwatch();

  /// When Back last asked the disc to close it.
  DateTime? _closeAsked;

  /// Back, with the disc's pop-up menu open over the film: close it. Discs
  /// have no key of their own for that, only Pop-up, which opens and closes.
  /// False when there's nothing to close, or the disc didn't: then Back does
  /// what it otherwise does, and nobody gets stuck.
  bool _closePopup() {
    if (!_overFilm) return false;
    final asked = _closeAsked;
    // It may still be fading out.
    if (asked != null) return DateTime.now().difference(asked) < const Duration(seconds: 1);
    _set(() => _closeAsked = DateTime.now());
    _nav('popup');
    return true;
  }

  /// A gamepad's View / Share button: the pop-up menu during a Blu-ray's
  /// film, or else the disc's root menu.
  void _padMenu() => _isBluray && !_filmAlone && (_programme || _overFilm) ? _nav('popup') : _menuCall('menu');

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
    final k = e.logicalKey;
    if (_isBackKey(k)) {
      // Held down, it's still one press: not "close the menu" and then more.
      if (e is KeyRepeatEvent) return KeyEventResult.handled;
      final ours = _tvPanel != _TvPanel.none || (_controls && _controlsScope.hasFocus);
      if (!ours && _closePopup()) return KeyEventResult.handled;
    }
    if (_ui == UiMode.tv) return _onKeyTv(e);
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
    if (inBar && k == LogicalKeyboardKey.gameButtonY) return _did(_hideControls);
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
    // Gamepad, as on a PlayStation: Y (triangle) and Start (Options) the
    // controls, bumpers chapters, triggers ±10 s; X play/pause, View (Share)
    // the disc's menu. (The TV layout takes Y and Start before this.)
    if (k == LogicalKeyboardKey.gameButtonX && !_menu) return _did(_togglePause);
    if (k == LogicalKeyboardKey.gameButtonSelect) return _did(_padMenu);
    if (k == LogicalKeyboardKey.gameButtonLeft1) return _did(() => _chapterStep(-1));
    if (k == LogicalKeyboardKey.gameButtonRight1) return _did(() => _chapterStep(1));
    if (_programme && !_menu) {
      if (k == LogicalKeyboardKey.gameButtonLeft2) return _did(() => _seek(-10));
      if (k == LogicalKeyboardKey.gameButtonRight2) return _did(() => _seek(10));
    }
    if ((k == LogicalKeyboardKey.gameButtonStart || k == LogicalKeyboardKey.gameButtonY) && _ui != UiMode.tv) {
      return _did(() {
        _showControls();
        _controlsScope.requestFocus();
      });
    }
    if (k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.mediaTrackNext) return _did(() => _chapterStep(1));
    if (k == LogicalKeyboardKey.pageUp || k == LogicalKeyboardKey.mediaTrackPrevious) return _did(() => _chapterStep(-1));
    if (k == LogicalKeyboardKey.keyM || k == LogicalKeyboardKey.contextMenu) return _did(() => _menuCall('menu'));
    if (k == LogicalKeyboardKey.keyT) return _did(() => _menuCall('title-menu'));
    if (k == LogicalKeyboardKey.keyP) return _did(() => _filmAlone ? _osd(Icons.block) : _nav('popup'));
    if (k == LogicalKeyboardKey.backspace) return _did(() => _nav('prev'));
    if (k == LogicalKeyboardKey.colorF0Red) return _did(() => _nav('red'));
    if (k == LogicalKeyboardKey.colorF1Green) return _did(() => _nav('green'));
    if (k == LogicalKeyboardKey.colorF2Yellow) return _did(() => _nav('yellow'));
    if (k == LogicalKeyboardKey.colorF3Blue) return _did(() => _nav('blue'));
    // Android's volume keys are left to Android: it shows its own volume
    // panel and changes whatever is playing the sound, Bluetooth included.
    if (Platform.isAndroid) return KeyEventResult.ignored;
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
    var w = box.width, h = box.width / _shownAspect;
    if (h > box.height) {
      h = box.height;
      w = h * _shownAspect;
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
    // Some discs play their warnings and logos as part of a menu, before it
    // has any buttons: a tap there is about skipping, not about the menu.
    if (_menu && (_menuButtons || !_skippable)) {
      final at = _onPicture(p, box);
      if (at != null) return _nav('mouse-click', at);
    }
    if (_skippable) {
      // With the Skip button off, a click is the skip.
      if (!_skipEnabled && _ui == UiMode.desktop) {
        _trySkip();
        return;
      }
      if (!_menuCallAllowed) _osd(Icons.block);
      _showSkip();
    }
    _controls ? _hideControls() : _showControls();
  }

  @override
  void dispose() {
    _memory.closed();
    _outputTimer?.cancel();
    _keepUpTimer?.cancel();
    _saveResume(leaving: true);
    _resumeTimer?.cancel();
    _reportTimer?.cancel();
    _speedTimer?.cancel();
    widget.api.stopPlaying(widget.disc).catchError((_) {});
    final c = _conversion;
    if (c != null) widget.api.endConversion(c.id).catchError((_) {});
    _osdTimer?.cancel();
    _lifecycle.dispose();
    // The next disc's player has its own claim on both.
    if (!_handingOff) {
      _releaseAudio();
      _keepAwake(false);
      if (Platform.isAndroid) _androidWindow.setMethodCallHandler(null);
    }
    if (_rememberVolume) PlayerPrefs.setVolume(_volume);
    FocusManager.instance.removeListener(_keepFocus);
    _hide?.cancel();
    _spinnerDelay?.cancel();
    _restoreEnd?.cancel();
    _stuckTimer?.cancel();
    _skipSettle?.cancel();
    _skipTimer?.cancel();
    _tvHide?.cancel();
    _seekFlashTimer?.cancel();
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
            if (_fastPending) const ColoredBox(color: Colors.black),
            // One for all of it, so that it doesn't start over between two
            // reasons for waiting.
            _loadingSign(),
          ]),
        ),
      ),
    );
  }

  /// Back: on a phone it leaves the player at once (to the shelf, upright
  /// again); with a remote it first shows the controls (or closes a TV
  /// panel), then leaves.
  bool get _canPop => (!_overFilm || _closeAsked != null) && switch (_ui) {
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
    if (_tvPanel == _TvPanel.none && _closePopup()) return;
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
        _outputChanged();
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
              wakelock: false, // see _keepAwake
              pauseUponEnteringBackgroundMode: false, // see _lifecycle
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

  Widget _loadingSign() {
    // Mobile has its play button in the middle: it moves out of the way.
    final aside = _ui == UiMode.mobile && _controls && _programme && !_fastPending;
    return IgnorePointer(
      child: AnimatedAlign(
        alignment: aside ? const Alignment(0, -0.45) : Alignment.center,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
        child: AnimatedScale(
          scale: aside ? 0.55 : 1,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
          child: _loading || _fastPending
              ? LoadingDisc(size: _ui == UiMode.tv ? 128 : 96)
              : SizedBox.square(dimension: _ui == UiMode.tv ? 128 : 96),
        ),
      ),
    );
  }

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
    int atLeast = 2,
  }) =>
      PopupMenuButton<T>(
        tooltip: tooltip,
        enabled: items.length >= atLeast,
        iconSize: iconSize,
        icon: Icon(icon, color: items.length >= atLeast ? color : color.withValues(alpha: 0.25)),
        onSelected: onSelected,
        itemBuilder: (_) => [
          for (final t in items) CheckedPopupMenuItem<T>(value: t, checked: selected(t), child: Text(label(t))),
        ],
      );

  Widget _audioPicker({double iconSize = 24, Color color = Colors.white}) => _picker<TrackChoice>(
        icon: Icons.audiotrack_outlined,
        tooltip: 'Audio',
        items: _audioTracks,
        label: _audioLine,
        atLeast: 1, // one track still says what it is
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

  /// Shown only for a title with several camera angles.
  Widget _anglePicker({double iconSize = 24}) => _picker<int>(
        icon: Icons.switch_video_outlined,
        tooltip: 'Camera angle',
        items: [for (var a = 1; a <= _angles; a++) a],
        label: (a) => 'Angle $a',
        selected: (a) => a == _angle,
        onSelected: _pickAngle,
        iconSize: iconSize,
      );

  Widget _timeline({double height = 28, double thickness = 4, double tagScale = 1, FocusNode? focusNode}) =>
      ChapterTimeline(
        position: _pos,
        duration: _dur,
        chapters: _chapterStarts,
        names: _chapterNames,
        onSeek: _seekTo,
        onHold: _holdTimeline,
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

  /// The playing title's chapter names, on the few discs that have them.
  List<String> get _chapterNames => _declared?.chapterNames ?? const [];

  String get _chapterText {
    if (_chapters <= 0) return '';
    final name = ChapterTimeline.nameOf(_chapterNames, _chapter);
    return 'Chapter ${_chapter + 1} of $_chapters${name == null ? '' : ' · $name'}';
  }

  String _fmt(Duration d) => ChapterTimeline.formatTime(d);
}
