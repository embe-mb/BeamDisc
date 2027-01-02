part of 'player.dart';

/// Mobile: big touch targets. Back, title, the disc's menus and the track
/// pickers on top, play/pause and chapter skips in the middle, the chapter
/// timeline at the bottom. Double-tap the left or right half to skip 10 s.
extension _MobileUi on _PlayerScreenState {
  Widget _buildMobile() {
    return LayoutBuilder(builder: (context, c) {
      final width = c.maxWidth;
      // Double-tap: ±10 s in the film; on the right, a skip before the menu.
      final dbl = (_programme || _skippable) && !_menu;
      // A Video CD's menus need the buttons too.
      final bars = _programme || _vcd != null;
      // First: the top bar has a button for it only where it doesn't stay.
      final pad = _vcd == null ? null : _mobileNumberPad(c);
      // The swipes are for the whole screen: a thumb often starts on the
      // controls' bottom bar, which the picture is behind.
      return GestureDetector(
        onVerticalDragStart: _isBluray || _hd != null || _vcd != null ? (d) => _swipeStart(d.globalPosition) : null,
        onVerticalDragUpdate: _isBluray || _hd != null || _vcd != null ? (d) => _swipeMove(d.delta.dy) : null,
        onHorizontalDragStart: _vcd != null && _menu ? (d) => _pageStart(d.globalPosition) : null,
        onHorizontalDragUpdate: _vcd != null && _menu ? (d) => _pageMove(d.delta.dx) : null,
        child: Stack(children: [
        Positioned.fill(
          child: _picture(
            onTap: _mobileTap,
            onLongPressStart: (d) => _steerStart(d.localPosition),
            onLongPressMoveUpdate: (d) => _steerMove(d.offsetFromOrigin),
            onLongPressEnd: (_) => _steerEnd(),
            // The position is kept in the state: the player redraws
            // between the two taps, and a local here was lost with it.
            onDoubleTapDown: dbl ? (d) => _doubleTapAt = d.localPosition : null,
            onDoubleTap: dbl ? () => _mobileDoubleTap(_doubleTapAt, width) : null,
          ),
        ),
        // Dim the picture under the controls.
        IgnorePointer(
          child: AnimatedOpacity(
            opacity: _controls && bars ? 1 : 0,
            duration: const Duration(milliseconds: 200),
            child: Container(color: Colors.black38),
          ),
        ),
        // Light spreading from a hold that took up a disc menu (Android).
        for (final r in _ripples)
          Positioned(
            left: r.$2.dx - _HoldRipple.reach,
            top: r.$2.dy - _HoldRipple.reach,
            child: _HoldRipple(key: ValueKey(r.$1), onDone: () => _set(() => _ripples.remove(r))),
          ),
        if (_seekFlash != null) _mobileSeekFlash(),
        if (_fatal != null) _errorBanner(),
        // The top bar (title, disc menus, tracks) only with the programme:
        // never over a disc's menus or what plays before them.
        if (bars) _mobileTopBar(),
        if (bars) _fade(align: Alignment.center, child: _mobileTransport()),
        if (_programme || _vcd != null && !_menu) _mobileBottomBar(),
        if (pad != null) pad,
        Positioned(
          right: 20,
          bottom: _controls && _programme ? 150 : 36,
          child: SafeArea(child: _skipButton(scale: 1.15)),
        ),
        Positioned(
          right: 20,
          bottom: _controls && _programme ? 150 : 36,
          child: SafeArea(child: _pipOffer()),
        ),
        ]),
      );
    });
  }

  // ---- a Blu-ray's or HD DVD's pop-up menu: swipe up to open it, down to close it -------

  /// How far a finger swipes for it.
  static const double _swipeReach = 60;

  void _swipeStart(Offset at) {
    // Android's own swipes begin at the very top and bottom of the screen.
    final mq = MediaQuery.of(context);
    final edge = max(24.0, mq.systemGestureInsets.bottom);
    _swiped = at.dy < edge || at.dy > mq.size.height - edge ? null : 0;
  }

  void _swipeMove(double dy) {
    final so = _swiped;
    if (so == null) return;
    final now = _swiped = so + dy;
    if (now.abs() < _swipeReach) return;
    _swiped = null; // once per swipe
    if (_vcd != null) return _showNumberPad(now < 0);
    if (_hd != null) {
      // Over the film, the disc's menu key opens its menu and closes it.
      if (now < 0 ? _menu || !_programme : !_menu || _hdTitle != _structure?.mainTitle?.n) return;
      if (now < 0) _hideControls();
    } else if (now > 0) {
      final asked = _closeAsked;
      // It may still be fading out: asked again, it would open.
      if (!_overFilm || !_popupOpen || (asked != null && DateTime.now().difference(asked) < const Duration(seconds: 1))) return;
      _set(() => _closeAsked = DateTime.now());
    } else {
      if (_filmAlone || (_menu ? !_overFilm || _popupOpen : !_programme)) return;
      _hideControls();
    }
    HapticFeedback.mediumImpact();
    _nav('popup');
  }

  // ---- a Video CD's menus: swipe up for the numbers, sideways for its pages --

  void _showNumberPad(bool show) {
    if (show == _numberPad || _padStays) return;
    HapticFeedback.mediumImpact();
    _set(() => _numberPad = show);
    if (show) _hideControls();
  }

  void _pageStart(Offset at) {
    // Android's Back begins at the sides.
    final mq = MediaQuery.of(context);
    final left = max(24.0, mq.systemGestureInsets.left), right = max(24.0, mq.systemGestureInsets.right);
    _swiped = at.dx < left || at.dx > mq.size.width - right ? null : 0;
  }

  void _pageMove(double dx) {
    final so = _swiped;
    if (so == null) return;
    final now = _swiped = so + dx;
    if (now.abs() < _swipeReach) return;
    _swiped = null; // once per swipe
    HapticFeedback.mediumImpact();
    _nav(now < 0 ? 'right' : 'left');
  }

  /// The numbers of a player's remote: beside a 4:3 picture on a phone held
  /// sideways, at the bottom of one held upright. Where it fits in the black
  /// there, it stays for as long as a menu is on.
  Widget _mobileNumberPad(BoxConstraints c) {
    final side = c.maxWidth > c.maxHeight;
    final safe = MediaQuery.paddingOf(context);
    final fit = _padRoom(c.biggest, side ? safe.right : safe.bottom);
    _padStays = fit != null && _menu;
    if (_padStays) _numberPad = false; // nothing for Back to close
    final shown = _numberPad || _padStays;
    final key = fit?.key ?? ((c.maxHeight - 40) / 4).clamp(44.0, 60.0);
    Widget button(Widget child, String tip, VoidCallback? onPressed) => Padding(
          padding: const EdgeInsets.all(3),
          child: Tooltip(
            message: tip,
            child: SizedBox.square(
              dimension: key - 6,
              child: TextButton(
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: Size.zero,
                  foregroundColor: Colors.white,
                  disabledForegroundColor: Colors.white24,
                  backgroundColor: Colors.white12,
                  shape: const CircleBorder(),
                  textStyle: TextStyle(fontSize: key * 0.37, fontWeight: FontWeight.w600),
                ),
                onPressed: onPressed == null
                    ? null
                    : () {
                        HapticFeedback.lightImpact();
                        onPressed();
                      },
                child: child,
              ),
            ),
          ),
        );
    Widget digit(int n) => button(Text('$n'), '$n', () => _typeDigit(n));
    return Align(
      alignment: side ? Alignment.centerRight : Alignment.bottomCenter,
      child: IgnorePointer(
        ignoring: !shown,
        child: AnimatedSlide(
          offset: shown ? Offset.zero : const Offset(0, 1.6),
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          child: AnimatedOpacity(
            opacity: shown ? 1 : 0,
            duration: const Duration(milliseconds: 180),
            child: Padding(
              padding: fit == null
                  ? EdgeInsets.only(right: max(8, safe.right), bottom: max(8, safe.bottom))
                  : side ? EdgeInsets.only(right: fit.edge) : EdgeInsets.only(bottom: fit.edge),
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(color: const Color(0xCC1C1C1E), borderRadius: BorderRadius.circular(24)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  for (final row in const [[1, 2, 3], [4, 5, 6], [7, 8, 9]])
                    Row(mainAxisSize: MainAxisSize.min, children: [for (final n in row) digit(n)]),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    button(const Icon(Icons.undo, size: 24), 'Return', _vcd!.canBack ? () => _nav('prev') : null),
                    digit(0),
                    button(const Text('OK', style: TextStyle(fontSize: 18)), 'OK', _numberOk),
                  ]),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---- hold and slide on a disc menu ----------------------------------------

  /// How far a finger slides for one step of the menu's highlight.
  static const double _steerStep = 56;

  void _steerStart(Offset at) {
    if (!_menu || _vcd != null) {
      // Out of a menu a hold shows the controls, as a tap does.
      _showControls();
      return;
    }
    // Android's long-press feedback, and light spreading from the finger:
    // steering has begun.
    HapticFeedback.vibrate();
    _set(() {
      _steering = true;
      _steerLeft = Offset.zero;
      if (Platform.isAndroid) _ripples.add((++_rippleCount, at));
    });
    _lastSteer = Offset.zero;
  }

  void _steerMove(Offset fromStart) {
    if (!_steering || !_menu) return;
    _steerLeft += fromStart - _lastSteer;
    _lastSteer = fromStart;
    // One axis at a time, the one the finger moved along most.
    while (_steerLeft.dx.abs() >= _steerStep || _steerLeft.dy.abs() >= _steerStep) {
      final horizontal = _steerLeft.dx.abs() >= _steerLeft.dy.abs();
      final String dir;
      if (horizontal) {
        dir = _steerLeft.dx > 0 ? 'right' : 'left';
        _steerLeft = Offset(_steerLeft.dx - _steerStep * _steerLeft.dx.sign, 0);
      } else {
        dir = _steerLeft.dy > 0 ? 'down' : 'up';
        _steerLeft = Offset(0, _steerLeft.dy - _steerStep * _steerLeft.dy.sign);
      }
      _nav(dir);
      // Each step is a press of a virtual arrow button: Android's keyboard
      // tap, as a keyboard gives for each letter.
      HapticFeedback.mediumImpact();
      if (!_steered) _set(() => _steered = true);
    }
  }

  void _steerEnd() {
    if (!_steering) return;
    _set(() => _steering = false);
  }

  /// A tap: on a disc menu (Android), it chooses the highlighted button,
  /// wherever it lands; hold and slide moves the highlight. Otherwise a
  /// button under the finger, or the controls.
  void _mobileTap(Offset p, Size box) {
    if (_menu && _vcd == null && (_steered || Platform.isAndroid)) {
      _set(() => _steered = false);
      // The virtual OK button.
      HapticFeedback.mediumImpact();
      _nav('select');
      return;
    }
    _tap(p, box);
  }

  void _mobileDoubleTap(Offset? at, double width) {
    if (at == null) return;
    final left = at.dx < width / 2;
    if (!_programme) {
      if (!left) _trySkip();
      return;
    }
    _seek(left ? -10 : 10);
    _seekFlashTimer?.cancel();
    _set(() {
      _seekFlash = left ? '−10 s' : '+10 s';
      _seekFlashLeft = left;
    });
    _seekFlashTimer = Timer(const Duration(milliseconds: 700), () => _set(() => _seekFlash = null));
  }

  Widget _mobileSeekFlash() => Align(
        alignment: _seekFlashLeft ? const Alignment(-0.6, 0) : const Alignment(0.6, 0),
        child: IgnorePointer(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
            decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(40)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(_seekFlashLeft ? Icons.fast_rewind : Icons.fast_forward, color: Colors.white, size: 30),
              const SizedBox(width: 8),
              Text(_seekFlash!, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      );

  Widget _mobileTopBar() => _fade(
        align: Alignment.topCenter,
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
                begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.black87, Colors.transparent]),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 8, 20),
              child: Row(children: [
                IconButton(
                  tooltip: 'Back to the shelf',
                  iconSize: 30,
                  padding: const EdgeInsets.all(12),
                  icon: const Icon(Icons.arrow_back, color: Colors.white),
                  onPressed: _leave,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    PlayingTitle(widget.disc,
                        logoSize: const Size(200, 44),
                        style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w600),
                        partStyle: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600)),
                    if (_chapterText.isNotEmpty && logoImage(widget.disc.meta) != null) const SizedBox(height: 5),
                    if (_chapterText.isNotEmpty)
                      Text(_chapterText,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 13)),
                  ]),
                ),
                // DVD: Top menu = the disc's title menu, Root menu = the
                // menu of what's playing. Blu-ray: Top and Pop-up menus.
                if (_vcd case final v?) ...[
                  _mBtn(Icons.home_outlined, 'Menu', () => _menuCall('menu'), size: 28),
                  _mBtn(Icons.undo, 'Return', v.canBack ? () => _nav('prev') : null, size: 28),
                  if (!_padStays) IconButton(
                    tooltip: 'Numbers (swipe up)',
                    iconSize: 28,
                    padding: const EdgeInsets.all(12),
                    color: Colors.white,
                    icon: const Icon(Icons.dialpad),
                    onPressed: () => _showNumberPad(!_numberPad),
                  ),
                ],
                if (!_filmAlone && !_isVcd)
                  _mBtn(Icons.home_outlined, 'Top menu', () => _menuCall(_isBluray ? 'menu' : 'title-menu'), size: 28),
                if (_isBluray && !_filmAlone)
                  _mBtn(Icons.menu_open, 'Pop-up menu', () => _nav('popup'), size: 28),
                if (!_isBluray && !_filmAlone && !_isVcd)
                  _mBtn(Icons.menu_book, 'Root menu', () => _menuCall('menu'), size: 28),
                _audioPicker(iconSize: 28),
                if (_isVcd) _voicePicker(iconSize: 28),
                if (!_isVcd || _subTracks.length > 1) _subPicker(iconSize: 28),
                if (_hasAngles) _anglePicker(iconSize: 28),
                if (_has3d) _stereoPicker(iconSize: 28),
                if (_canConvert) _qualityPicker(iconSize: 28),
              ]),
            ),
          ),
        ),
      );

  Widget _mobileTransport() => Row(mainAxisSize: MainAxisSize.min, children: [
        _mBtn(Icons.skip_previous, _vcd == null ? 'Previous chapter' : 'Previous', (_vcd?.canPrevious ?? _chapters > 0) ? () => _chapterStep(-1) : null, size: 36),
        const SizedBox(width: 40),
        Material(
          color: Colors.white.withValues(alpha: 0.18),
          shape: const CircleBorder(),
          child: IconButton(
            tooltip: _playing ? 'Pause' : 'Play',
            iconSize: 56,
            padding: const EdgeInsets.all(14),
            color: Colors.white,
            icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
            onPressed: () {
              _togglePause();
              _showControls();
            },
          ),
        ),
        const SizedBox(width: 40),
        _mBtn(Icons.skip_next, _vcd == null ? 'Next chapter' : 'Next', (_vcd?.canNext ?? _chapters > 0) ? () => _chapterStep(1) : null, size: 36),
      ]);

  Widget _mobileBottomBar() => _fade(
        align: Alignment.bottomCenter,
        child: FocusScope(
          node: _controlsScope,
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                  begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: [Colors.black87, Colors.transparent]),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 40, 20, 8),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  _timeline(height: 40, thickness: 5, tagScale: 1.15),
                  Row(children: [
                    Text(_fmt(_pos), style: const TextStyle(color: Colors.white, fontSize: 13)),
                    if (_colours) Padding(padding: const EdgeInsets.only(left: 12), child: _colourKeys(size: 16)),
                    Expanded(
                      child: _hasPip
                          ? Center(
                              child: PipSwitch(
                                on: _pipOn,
                                onPressed: () {
                                  HapticFeedback.lightImpact();
                                  _showControls();
                                  _togglePip();
                                },
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    Text('-${_fmt(_dur - _pos < Duration.zero ? Duration.zero : _dur - _pos)}',
                        style: const TextStyle(color: Colors.white70, fontSize: 13)),
                  ]),
                  const SizedBox(height: 10),
                ]),
              ),
            ),
          ),
        ),
      );

  Widget _mBtn(IconData icon, String tip, VoidCallback? onPressed, {double size = 32}) => IconButton(
        tooltip: tip,
        iconSize: size,
        padding: const EdgeInsets.all(12),
        color: Colors.white,
        disabledColor: Colors.white24,
        icon: Icon(icon),
        onPressed: onPressed == null
            ? null
            : () {
                // Before, not after: what it does may hide them.
                _showControls();
                onPressed();
              },
      );
}

/// Rings of light spreading from where a hold took up a disc menu, like
/// ripples on water. It runs once and then removes itself.
class _HoldRipple extends StatefulWidget {
  const _HoldRipple({super.key, required this.onDone});

  final VoidCallback onDone;

  /// How far the outermost ring spreads (logical pixels).
  static const double reach = 120;

  @override
  State<_HoldRipple> createState() => _HoldRippleState();
}

class _HoldRippleState extends State<_HoldRipple> with SingleTickerProviderStateMixin {
  late final AnimationController _t = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..forward().whenComplete(widget.onDone);

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: RepaintBoundary(
          child: CustomPaint(
            size: const Size.square(_HoldRipple.reach * 2),
            painter: _RipplePainter(_t),
          ),
        ),
      );
}

class _RipplePainter extends CustomPainter {
  _RipplePainter(this.t) : super(repaint: t);

  final Animation<double> t;

  /// Three rings, each starting a little after the one before.
  static const _rings = 3;
  static const _stagger = 0.16;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final v = t.value;
    // A soft glow under the finger, fading as the rings leave it.
    final glow = (1 - v / 0.5).clamp(0.0, 1.0);
    if (glow > 0) {
      canvas.drawCircle(
        c,
        28 + 14 * v,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.22 * glow)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
      );
    }
    for (var i = 0; i < _rings; i++) {
      final p = ((v - i * _stagger) / (1 - (_rings - 1) * _stagger)).clamp(0.0, 1.0);
      if (p <= 0 || p >= 1) continue;
      final spread = Curves.easeOutCubic.transform(p);
      final radius = 12 + (_HoldRipple.reach - 16) * spread;
      final fade = (1 - p) * (1 - p);
      final width = 4.5 - 3.5 * spread;
      // A wide blurred halo and a thin bright line: light rather than paint.
      canvas.drawCircle(
        c,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width * 3
          ..color = const Color(0xFFBFE6FF).withValues(alpha: 0.28 * fade)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
      canvas.drawCircle(
        c,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = Colors.white.withValues(alpha: 0.7 * fade),
      );
    }
  }

  @override
  bool shouldRepaint(_RipplePainter old) => old.t != t;
}

