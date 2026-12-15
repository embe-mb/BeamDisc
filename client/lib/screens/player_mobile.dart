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
      return Stack(children: [
        Positioned.fill(
          child: _picture(
            onTap: _tap,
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
        if (_loading) _spinner(),
        if (_seekFlash != null) _mobileSeekFlash(),
        if (_fatal != null) _errorBanner(),
        _mobileTopBar(),
        if (_programme) _fade(align: Alignment.center, child: _mobileTransport()),
        if (_programme) _mobileBottomBar(),
        Positioned(
          right: 20,
          bottom: _controls && _programme ? 150 : 36,
          child: SafeArea(child: _skipButton(scale: 1.15)),
        ),
      ]);
    });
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
                    if (_programme && _chapterText.isNotEmpty)
                      Text(_chapterText, style: const TextStyle(color: Colors.white70, fontSize: 13)),
                  ]),
                ),
                if (_onMenu)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(20)),
                    child: const Text('Disc menu: tap an option', style: TextStyle(color: Colors.white, fontSize: 13)),
                  ),
                if (_programme) ...[
                  // DVD: Top menu = the disc's title menu, Root menu = the
                  // menu of what's playing. Blu-ray: Top and Pop-up menus.
                  _mBtn(Icons.home_outlined, 'Top menu', () => _menuCall(_isBluray ? 'menu' : 'title-menu'), size: 28),
                  if (_isBluray)
                    _mBtn(Icons.picture_in_picture_alt, 'Pop-up menu', () => _nav('popup'), size: 28)
                  else
                    _mBtn(Icons.menu_book, 'Root menu', () => _menuCall('menu'), size: 28),
                  _titlePicker(iconSize: 28),
                  _audioPicker(iconSize: 28),
                  _subPicker(iconSize: 28),
                ],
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
