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
      // The swipes are for the whole screen: a thumb often starts on the
      // controls' bottom bar, which the picture is behind.
      return GestureDetector(
        onVerticalDragStart: _isBluray ? (d) => _swipeStart(d.globalPosition) : null,
        onVerticalDragUpdate: _isBluray ? (d) => _swipeMove(d.delta.dy) : null,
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
            opacity: _controls && _programme ? 1 : 0,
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
        if (_programme) _mobileTopBar(),
        if (_programme) _fade(align: Alignment.center, child: _mobileTransport()),
        if (_programme) _mobileBottomBar(),
        Positioned(
          right: 20,
          bottom: _controls && _programme ? 150 : 36,
          child: SafeArea(child: _skipButton(scale: 1.15)),
        ),
        ]),
      );
    });
  }

  // ---- a Blu-ray's pop-up menu: swipe up to open it, down to close it -------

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
    if (now > 0) {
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

  // ---- hold and slide on a disc menu ----------------------------------------

  /// How far a finger slides for one step of the menu's highlight.
  static const double _steerStep = 56;

  void _steerStart(Offset at) {
    if (!_menu) {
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
    if (_menu && (_steered || Platform.isAndroid)) {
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
                    Text(widget.disc.title,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w600)),
                    if (_chapterText.isNotEmpty)
                      Text(_chapterText,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 13)),
                  ]),
                ),
                // DVD: Top menu = the disc's title menu, Root menu = the
                // menu of what's playing. Blu-ray: Top and Pop-up menus.
                if (!_filmAlone)
                  _mBtn(Icons.home_outlined, 'Top menu', () => _menuCall(_isBluray ? 'menu' : 'title-menu'), size: 28),
                if (_isBluray && !_filmAlone)
                  _mBtn(Icons.picture_in_picture_alt, 'Pop-up menu', () => _nav('popup'), size: 28),
                if (!_isBluray)
                  _mBtn(Icons.menu_book, 'Root menu', () => _menuCall('menu'), size: 28),
                _audioPicker(iconSize: 28),
                _subPicker(iconSize: 28),
                if (_hasAngles) _anglePicker(iconSize: 28),
                if (_canConvert) _qualityPicker(iconSize: 28),
              ]),
            ),
          ),
        ),
      );

  Widget _mobileTransport() => Row(mainAxisSize: MainAxisSize.min, children: [
        _mBtn(Icons.skip_previous, 'Previous chapter', _chapters > 0 ? () => _chapterStep(-1) : null, size: 36),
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
        _mBtn(Icons.skip_next, 'Next chapter', _chapters > 0 ? () => _chapterStep(1) : null, size: 36),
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
                    const Spacer(),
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
                onPressed();
                _showControls();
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

