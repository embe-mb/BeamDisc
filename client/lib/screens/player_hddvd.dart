part of 'player.dart';

/// mpv, as the menus of an HD DVD drive it: each title is a file of its own.
class _HdMpv implements HdPlayer {
  _HdMpv(this.state);
  final _PlayerScreenState state;
  final _since = Stopwatch()..start();
  int _title = -1;
  double? _at;
  double _asked = 0;
  bool _ready = false, _over = false, _paused = false;
  Future<void> _opening = Future.value();

  NativePlayer get _mpv => state._mpv;

  /// The playlist counts pictures of 1/60 s; they last a thousandth longer.
  static const _slow = 1.001;
  String _url(int n) => state.widget.api.hdDvdTitleUrl(state.widget.disc, n);

  @override
  void open(int n, double at, {required bool paused}) {
    _over = false;
    _paused = paused;
    if (n == _title && _ready) return _go(at);
    _title = n;
    _ready = false;
    _asked = at;
    _at = null;
    state._hdOpened(n);
    final s = state;
    _opening = _opening.then((_) async {
      if (_title != n || !s.mounted || s._closing) return;
      await _mpv.setProperty('chapters-file', s.widget.api.hdDvdChaptersUrl(s.widget.disc, n));
      s._seen.remove('eof-reached');
      await loadDisc(_mpv, _url(n), s.widget.api.authHeaders,
          start: at > 0 ? Duration(milliseconds: (at * _slow * 1000).round()) : null);
      if (_paused) await _mpv.setProperty('pause', 'yes');
      s._hdTracks();
    }, onError: (_) {});
  }

  void _go(double at) {
    _over = false;
    state._seen.remove('eof-reached');
    _asked = at;
    _at = at;
    _since.reset();
    _waiting = true;
    _mpv.command(['seek', (at * _slow).toStringAsFixed(3), 'absolute', 'exact']);
    _mpv.setProperty('pause', _paused ? 'yes' : 'no');
  }

  bool _waiting = false;

  /// mpv says where it is.
  Future<void> moved(double seconds) async {
    final t = seconds / _slow;
    if (!_ready) {
      final n = _title;
      if (await _mpv.getProperty('path') != _url(n) || n != _title) return;
      _ready = true;
      _waiting = false;
      _smallSent = false;
      _placeSmall();
    }
    // Still from before it was sent somewhere else.
    if (_waiting && (t - _asked).abs() > 1 && _since.elapsedMilliseconds < 1500) return;
    _waiting = false;
    _at = t;
    _since.reset();
  }

  void finished() {
    if (_ready && !_waiting) _over = true;
  }

  @override
  void blank() {
    _title = -1;
    _ready = false;
    _at = null;
    _opening = _opening.then((_) => _title == -1 ? _mpv.command(['stop']) : Future.value(), onError: (_) {});
  }

  @override
  void seek(double at) => _ready ? _go(at) : _asked = at;
  @override
  void play() {
    _paused = false;
    _mpv.setProperty('pause', 'no');
  }

  @override
  void pause() {
    _paused = true;
    _mpv.setProperty('pause', 'yes');
  }

  @override
  double? get position {
    final at = _at;
    if (at == null) return null;
    return _paused || _waiting || !state._playing ? at : at + min(_since.elapsedMicroseconds / 1e6, 0.1);
  }

  @override
  bool get ended => _over;
  @override
  void audio(int n) => state._hdTracks();
  @override
  void subtitle(int n, bool visible) => state._hdTracks();
  @override
  void layout(double x, double y, double scale, double seconds) {
    state._hdFrame.value = (at: Rect.fromLTWH(x, y, 1920 * scale, 1080 * scale), time: seconds);
    _placeSmall();
  }

  HdSmall? _small;
  bool _smallSent = false;
  bool get smallShown => (_small?.opacity ?? 0) > 0;

  @override
  void small(HdSmall? place) {
    _small = place;
    _placeSmall();
  }

  /// mpv draws it over the film, so it goes by the film's own frame. What mpv
  /// is told lasts for one file: before that's open there's no use telling.
  void _placeSmall() {
    final s = _small;
    if (!_ready || s == null && !_smallSent) return;
    _smallSent = s != null;
    final film = state._hdFrame.value.at, by = film.width > 0 ? 1920 / film.width : 1.0;
    _mpv.setProperty('disc-pip-place', s == null ? '' : [
      (s.x - film.left) * by, (s.y - film.top) * by, s.scale * by,
      for (final v in s.crop) v * by,
      s.opacity,
    ].map((v) => v.toStringAsFixed(4)).join(' '));
  }

  @override
  void level(String what, double v) {}
  @override
  void sound(Uint8List wav) => state._sounds.play(wav, volume: state._volume, muted: state._muted);
}

/// An HD DVD played with its own menus (lib/hddvd).
extension _HdPlay on _PlayerScreenState {
  /// False when this disc's can't be shown: the film plays by itself then.
  Future<bool> _setUpHd() async {
    if (widget.fastPlay || !hdMenusOn) return false;
    try {
      final id = widget.disc;
      final files = await widget.api.hdDvdFiles(id);
      final b = files == null ? null : await files.read('${HdFiles.root}${files.playlist}');
      final list = b == null ? null : HdPlaylist.parse(decodePage(b));
      if (list == null || !mounted) return false;
      final prefs = await SharedPreferences.getInstance();
      final key = 'hddvd.${id.id}';
      Map<String, String> kept = {};
      // Kept with the profile, like what Blu-rays save; without an account,
      // or from before that, on this device.
      final saves = await DiscSaves.of(widget.api);
      await saves?.fetch();
      final ours = await saves?.readHdDvd(id.id);
      if (!mounted) return false;
      if (ours != null) {
        kept = ours;
      } else {
        try {
          kept = (jsonDecode(prefs.getString(key) ?? '{}') as Map).cast<String, String>();
        } catch (_) {}
      }
      var unsaved = false;
      final keeping = kept;
      if (saves != null) {
        saves.beforeSend = () async {
          if (!unsaved) return;
          unsaved = false;
          await saves.writeHdDvd(id.id, keeping);
        };
        _saves = saves;
        _savesTimer = Timer.periodic(const Duration(seconds: 5), (_) => saves.send());
      }
      final player = _HdMpv(this);
      final run = HdRuntime(
        files: files!,
        playlist: list,
        player: player,
        menuLanguage: Platform.localeName.split(RegExp('[_-]')).first,
        log: devEnv['BEAMDISC_HD_LOG'] == '1' ? (s) => debugPrint('[hddvd] $s') : null,
        store: HdStore(kept: kept, save: (v) {
          unsaved = true;
          if (saves != null) return;
          final s = jsonEncode(v);
          if (s.length < 512 << 10) prefs.setString(key, s);
        }),
      );
      final film = (await widget.api.structure(id))?.mainTitle;
      if (film != null) {
        final picked = startingTracks(film.audio, film.subs, (await LanguagePrefs.audio()).dvd);
        final a = film.audio.indexWhere((t) => t.id == picked.audio), s = film.subs.indexWhere((t) => t.id == picked.sub);
        if (a >= 0) run.audioTrack = a + 1;
        if (s >= 0) {
          run
            ..subtitleTrack = s + 1
            ..subtitleVisible = true;
        }
      }
      if (!mounted) return false;
      _hdPlayer = player;
      _hdMedia = HdMedia(run.read);
      run
        ..onChange = _hdChanged
        ..onEnd = _leaveNow;
      _hd = run;
      _hideControls();
      // The last picture stays until the menus go on by themselves.
      await _mpv.setProperty('keep-open-pause', 'no');
      final clock = Stopwatch()..start();
      _hdTimer = Timer.periodic(const Duration(milliseconds: 16), (_) => run.tick(clock.elapsedMicroseconds / 1e6));
      return true;
    } catch (e) {
      debugPrint('[hddvd] $e');
      return false;
    }
  }

  void _hdStop() {
    _hdTimer?.cancel();
    _hd?.close();
    _hdMedia?.dispose();
  }

  /// The film goes on without the menus.
  Future<void> _hdLeave() async {
    final media = _hdMedia;
    _hdTimer?.cancel();
    _hd?.close();
    _set(() {
      _hd = null;
      _hdPlayer = null;
      _hdMedia = null;
      _menu = _menuButtons = _overButton = false;
    });
    // What's on screen may still be drawing from it.
    WidgetsBinding.instance.addPostFrameCallback((_) => media?.dispose());
    await _mpv.setProperty('keep-open-pause', 'yes');
    // Without them nothing else sets the chapters.
    await _mpv.setProperty('chapters-file', widget.api.hdDvdChaptersUrl(widget.disc, _hdTitle));
  }

  void _hdOpened(int n) {
    _set(() {
      _hdTitle = n;
      _title = n - 1;
      _pos = _drawnPos = Duration.zero;
    });
  }

  /// Something on the menus moved.
  void _hdChanged() {
    _hdPaint.value++;
    final menu = _hd!.menuShown(_hdMedia!.natural);
    if (menu == _menu) return;
    if (menu) _hideControls();
    _set(() {
      _menu = _menuButtons = menu;
      if (menu) _menuSeen = true;
    });
    if (!menu) _hdTracks();
  }

  /// The tracks the disc (or the viewer, through it) chose.
  void _hdTracks() {
    final run = _hd;
    final t = _structure?.titles.where((t) => t.n == _hdTitle || t.sameAs.contains(_hdTitle)).firstOrNull;
    if (run == null || t == null) return;
    int? pid(List<DiscTrack> l, int n) => n > 0 && n <= l.length ? l[n - 1].id : null;
    _wantAudio = pid(t.audio, run.audioTrack);
    _wantSub = run.subtitleVisible ? pid(t.subs, run.subtitleTrack) ?? 0 : 0;
    _restoreEnd?.cancel();
    _restoreEnd = null;
    _restoreTries = 0;
    _restoreTracks();
  }

  /// A track picked from the app's own list: the disc is told, so that its
  /// menus show the same.
  Future<void> _hdChose(String id, {required bool sub}) async {
    final run = _hd!;
    if (id == 'no') return run.chose(visible: false);
    try {
      final all = jsonDecode(await _mpv.getProperty('track-list')) as List;
      final src = all.firstWhere((t) => t['type'] == (sub ? 'sub' : 'audio') && '${t['id']}' == id)['src-id'];
      final t = _structure?.titles.where((t) => t.n == _hdTitle || t.sameAs.contains(_hdTitle)).firstOrNull;
      final n = (sub ? t?.subs : t?.audio)?.indexWhere((e) => e.id == src) ?? -1;
      if (n < 0 || !mounted) return;
      sub ? run.chose(subtitle: n + 1, visible: true) : run.chose(audio: n + 1);
    } catch (_) {} // the menus only don't show it
  }

  void _hdNav(String action, Offset? at) {
    final run = _hd!;
    final p = at == null ? null : Offset(at.dx * 1920, at.dy * 1080);
    if (action == 'mouse-move' || action == 'mouse-click') {
      final on = p != null && run.point(p, _hdMedia!.natural, press: action == 'mouse-click');
      if (on != _overButton) _set(() => _overButton = on);
      if (!on && action == 'mouse-click') _controls ? _hideControls() : _showControls();
      return;
    }
    final k = const {
      'left': HdRuntime.left, 'right': HdRuntime.right, 'up': HdRuntime.up, 'down': HdRuntime.down, 'select': HdRuntime.enter,
      'prev': HdRuntime.back, 'menu': HdRuntime.menu, 'popup': HdRuntime.menu, 'title-menu': HdRuntime.topMenu, //
      // The remote's A to D.
      'red': 0x70, 'green': 0x71, 'yellow': 0x72, 'blue': 0x73,
    }[action];
    if (k == null) return;
    final ok = run.key(k);
    if (!ok && const {'menu', 'popup', 'title-menu', 'prev'}.contains(action)) _osd(Icons.block);
  }

  /// The menus, over the picture.
  Widget _hdMenus() => IgnorePointer(
        child: RepaintBoundary(
          child: CustomPaint(size: Size.infinite, painter: HdMenuPainter(_hd!, _hdMedia!, repaint: Listenable.merge([_hdPaint, _hdMedia!]))),
        ),
      );

  /// The film, made small or moved where the disc puts it.
  Widget _hdPlaced(Rect picture, Widget video) => ValueListenableBuilder(
        valueListenable: _hdFrame,
        child: video,
        builder: (_, f, child) => TweenAnimationBuilder<Rect?>(
          tween: RectTween(end: f.at),
          duration: Duration(milliseconds: (f.time * 1000).round().clamp(0, 10000)),
          child: child,
          builder: (_, r, child) {
            final k = picture.width / 1920, s = r!.width / 1920;
            return Transform(
              transform: Matrix4.translationValues(picture.left + r.left * k - picture.left * s, picture.top + r.top * k - picture.top * s, 0)
                ..scaleByDouble(s, s, 1, 1),
              child: child,
            );
          },
        ),
      );
}
