part of 'player.dart';

/// Desktop: a player bar with every control. Windowed,
/// the bar sits under the picture; fullscreen, it floats over it and hides
/// with the mouse. Double-click the picture (or F / F11) for fullscreen, the
/// wheel or Up/Down for volume.
extension _DesktopUi on _PlayerScreenState {
  static const _barColor = Color(0xFF1C1C1E);
  static const _accent = Color(0xFFFF8C1A);

  Widget _buildDesktop() {
    final hasBar = _programme || _vcd != null;
    final video = Stack(children: [
      Positioned.fill(
        child: Listener(
          onPointerSignal: (e) {
            if (e is PointerScrollEvent && !_menu) _setVolume(_volume - e.scrollDelta.dy / 20);
          },
          child: _picture(onTap: _tap, onDoubleTap: _menu ? null : _toggleFullscreen),
        ),
      ),
      if (_fatal != null) _errorBanner(),
      // The title only over the programme in fullscreen: never over a
      // disc's menus or what plays before them.
      if (_fullscreen && hasBar) _desktopTopOverlay(),
      Positioned(right: 24, bottom: _fullscreen && hasBar && _controls ? 110 : 24, child: _skipButton()),
      Positioned(right: 24, bottom: _fullscreen && hasBar && _controls ? 110 : 24, child: _pipOffer(key: 'Press I')),
      if (_numberPad)
        Positioned(left: 0, right: 0, bottom: _fullscreen ? 96 : 12, child: Center(child: _numberPadPanel())),
      if (_fullscreen && hasBar) _fade(align: Alignment.bottomCenter, child: _desktopBar()),
    ]);
    if (_fullscreen || !hasBar) return video;
    return Column(children: [Expanded(child: video), _desktopBar()]);
  }

  Future<void> _toggleFullscreen() async {
    if (!_isDesktopOs) return;
    final f = !_fullscreen;
    await AppWindow.setFullScreen(f);
    _set(() => _fullscreen = f);
    _showControls();
  }

  KeyEventResult _onKeyDesktop(KeyEvent e) {
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.f11 || (k == LogicalKeyboardKey.keyF && !_menu)) return _did(_toggleFullscreen);
    if (k == LogicalKeyboardKey.escape && _fullscreen) return _did(_toggleFullscreen);
    if (!_menu && _programme && !_controlsScope.hasFocus) {
      if (k == LogicalKeyboardKey.arrowUp) return _did(() => _setVolume(_volume + 5));
      if (k == LogicalKeyboardKey.arrowDown) return _did(() => _setVolume(_volume - 5));
    }
    return KeyEventResult.ignored;
  }

  /// The title over the programme in fullscreen (the bar has Eject and
  /// exit-fullscreen).
  Widget _desktopTopOverlay() => _fade(
        align: Alignment.topCenter,
        child: Container(
          padding: const EdgeInsets.fromLTRB(8, 10, 16, 20),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
                begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.black87, Colors.transparent]),
          ),
          child: Row(children: [
            const SizedBox(width: 12),
            Expanded(
              child: PlayingTitle(widget.disc,
                  logoSize: const Size(300, 72),
                  style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700),
                  partStyle: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
            ),
          ]),
        ),
      );

  Widget _desktopBar() => FocusScope(
        node: _controlsScope,
        child: MouseRegion(
          onHover: (_) => _showControls(),
          child: Container(
            decoration: const BoxDecoration(
              color: _barColor,
              border: Border(top: BorderSide(color: Color(0xFF2E2E30))),
            ),
            padding: const EdgeInsets.fromLTRB(10, 2, 10, 4),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                SizedBox(
                  width: 62,
                  child: Text(_fmt(_pos), style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ),
                Expanded(
                  child: ChapterTimeline(
                    position: _pos,
                    duration: _dur,
                    chapters: _chapterStarts,
                    names: _chapterNames,
                    onSeek: _seekTo,
                    onHold: _holdTimeline,
                    height: 24,
                    thickness: 4,
                    color: _accent,
                    trackColor: Colors.white24,
                  ),
                ),
                SizedBox(
                  width: 62,
                  child: Text(_fmt(_dur),
                      textAlign: TextAlign.right, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ),
              ]),
              // A window the size of a 4:3 disc is narrow: what the buttons
              // need comes first, then the volume, then the texts.
              LayoutBuilder(builder: (context, c) {
                final others = (_hasAngles ? 44 : 0) + (_has3d ? 44 : 0) + (_canConvert ? 44 : 0) + (_vcd != null ? 190 : 0);
                final pipNamed = c.maxWidth >= 660 + others + PipSwitch.denseWidth;
                final extra = others + (_hasPip ? (pipNamed ? PipSwitch.denseWidth : 48) : 0);
                final texts = c.maxWidth >= 860 + extra, slider = c.maxWidth >= 660 + extra;
                return Row(children: [
                _dBtn(_playing ? Icons.pause : Icons.play_arrow, _playing ? 'Pause (Space)' : 'Play (Space)',
                    _togglePause,
                    size: 26),
                _dBtn(Icons.eject, 'Eject (back to the shelf)', _leave),
                _sep(),
                _dBtn(Icons.skip_previous, _vcd == null ? 'Previous chapter (Page Up)' : 'Previous (Page Up)',
                    (_vcd?.canPrevious ?? _chapters > 0) ? () => _chapterStep(-1) : null),
                _dBtn(Icons.fast_rewind, 'Back 10 s (Left)', () => _seek(-10)),
                _dBtn(Icons.fast_forward, 'Forward 10 s (Right)', () => _seek(10)),
                _dBtn(Icons.skip_next, _vcd == null ? 'Next chapter (Page Down)' : 'Next (Page Down)',
                    (_vcd?.canNext ?? _chapters > 0) ? () => _chapterStep(1) : null),
                _sep(),
                // DVD: Top menu = the disc's title menu, Root menu = the menu
                // of what's playing. Blu-ray has only the top menu.
                if (_vcd case final v?) ...[
                  _dBtn(Icons.home_outlined, 'Menu (M)', () => _menuCall('menu')),
                  _dBtn(Icons.undo, 'Return (Backspace)', v.canBack ? () => _nav('prev') : null),
                  ..._vcdButtons(),
                ],
                if (!_filmAlone && !_isVcd)
                  _dBtn(Icons.home_outlined, 'Top menu (T)', () => _menuCall(_isBluray ? 'menu' : 'title-menu')),
                if (!_isBluray && !_filmAlone && !_isVcd) _dBtn(Icons.menu_book, 'Root menu (M)', () => _menuCall('menu')),
                if (_isBluray && !_filmAlone) _dBtn(Icons.menu_open, 'Pop-up menu (P)', () => _nav('popup')),
                if (_colours) _colourKeys(size: 11),
                _sep(),
                _audioPicker(iconSize: 20),
                // (Video CDs have no subtitles of their own.)
                if (_isVcd) _voicePicker(),
                if (!_isVcd || _subTracks.length > 1) _subPicker(iconSize: 20),
                if (_hasAngles) _anglePicker(iconSize: 20),
                if (_has3d) _stereoPicker(iconSize: 20),
                if (_hasPip)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: PipSwitch(
                      dense: true,
                      named: pipNamed,
                      on: _pipOn,
                      tip: _pipOn ? 'Turn off picture-in-picture (I)' : 'Turn on picture-in-picture (I)',
                      onPressed: () {
                        _showControls();
                        _togglePip();
                      },
                    ),
                  ),
                if (_canConvert) _qualityPicker(iconSize: 20),
                // The text takes what room is left: a chapter's name can be long.
                Expanded(
                  child: texts && _chapterText.isNotEmpty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(_chapterText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                              style: const TextStyle(color: Colors.white60, fontSize: 12)),
                        )
                      : const SizedBox(),
                ),
                _dBtn(_muted || _volume == 0 ? Icons.volume_off : Icons.volume_up, _muted ? 'Unmute' : 'Mute',
                    _toggleMute),
                if (slider)
                SizedBox(
                  width: 110,
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      activeTrackColor: _accent,
                      inactiveTrackColor: Colors.white24,
                      thumbColor: Colors.white,
                      overlayShape: SliderComponentShape.noOverlay,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                    ),
                    child: Slider(value: _volume.clamp(0, 100), max: 100, onChanged: _setVolume),
                  ),
                ),
                const SizedBox(width: 10),
                if (texts)
                SizedBox(
                  width: 36,
                  child: Text('${_volume.round()}%', style: const TextStyle(color: Colors.white60, fontSize: 11)),
                ),
                _dBtn(_fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
                    _fullscreen ? 'Exit fullscreen (F)' : 'Fullscreen (F)', _toggleFullscreen),
                ]);
              }),
            ]),
          ),
        ),
      );

  Widget _sep() =>
      Container(width: 1, height: 20, margin: const EdgeInsets.symmetric(horizontal: 6), color: Colors.white12);

  Widget _dBtn(IconData icon, String tip, VoidCallback? onPressed, {double size = 20}) => IconButton(
        tooltip: tip,
        iconSize: size,
        visualDensity: VisualDensity.compact,
        color: Colors.white,
        disabledColor: Colors.white24,
        hoverColor: Colors.white12,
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
