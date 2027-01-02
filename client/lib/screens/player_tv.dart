part of 'player.dart';

/// TV: nothing over the picture until asked. Up shows the transport
/// (timeline, time, play/pause, ±10 s, chapters, volume); OK (or the Menu /
/// Start button, or Back) opens a translucent side menu with the disc's
/// menus, chapters, tracks and Exit. On a disc menu, OK presses the disc's
/// button, so the side menu is on Menu / Start / Back there. A Video CD's
/// menus are worked by number: OK opens a number pad.
extension _TvUi on _PlayerScreenState {
  static bool _isMenuKey(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.contextMenu ||
      k == LogicalKeyboardKey.gameButtonStart ||
      k == LogicalKeyboardKey.gameButtonMode ||
      k == LogicalKeyboardKey.info ||
      k == LogicalKeyboardKey.tab;

  // ---- keys -----------------------------------------------------------------

  KeyEventResult _onKeyTv(KeyEvent e) {
    final k = e.logicalKey;
    if (_tvPanel != _TvPanel.none) {
      _tvKeepOpen();
      if (_tvPanel == _TvPanel.numbers && _typed.isNotEmpty) {
        // On the way to the next digit; leaving drops what was typed.
        if (_dirs.containsKey(k)) _awaitDigit();
        if (_isBackKey(k) || _isMenuKey(k)) _dropTyped();
      }
      if (_isBackKey(k)) return _did(_tvBack);
      if (_isMenuKey(k)) {
        return _did(() => _tvPanel == _TvPanel.sidebar ? _tvClose() : _tvOpen(_TvPanel.sidebar));
      }
      if (k == LogicalKeyboardKey.mediaPlayPause) return _did(_togglePause);
      if (k == LogicalKeyboardKey.gameButtonY) return _did(_tvClose);
      // Arrows and OK belong to the panel's buttons.
      return KeyEventResult.ignored;
    }

    if (_isBackKey(k) || _isMenuKey(k)) return _did(() => _tvOpen(_TvPanel.sidebar));
    if (k == LogicalKeyboardKey.gameButtonY) {
      return _did(() => _tvOpen(_programme ? _TvPanel.transport : _TvPanel.sidebar));
    }

    if (_menu) {
      // Left and Right turn the pages. Up and Down have nothing to move
      // through: they lead to the numbers too.
      if (_vcd != null &&
          (_isSelectKey(k) || k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown)) {
        return _did(() => _tvOpen(_TvPanel.numbers));
      }
      if (_dirs.containsKey(k)) return _did(() => _nav(_dirs[k]!));
      if (_isSelectKey(k)) return _did(() => _nav('select'));
      return _commonKeys(k);
    }

    if (_isSelectKey(k)) {
      return _did(() => _skipVisible ? _skip() : _pipOfferVisible ? _takePip() : _tvOpen(_TvPanel.sidebar));
    }
    if (k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.mediaPlayPause) return _did(_togglePause);
    if (_programme) {
      if (k == LogicalKeyboardKey.arrowUp) return _did(() => _tvOpen(_TvPanel.transport));
      if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.mediaRewind) return _did(() => _seek(-10));
      if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.mediaFastForward) return _did(() => _seek(10));
    }
    return _commonKeys(k);
  }

  void _tvOpen(_TvPanel p) {
    _set(() {
      _tvPanel = p;
      _tvSubmenu = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (p == _TvPanel.transport) {
        _tvPlayFocus.requestFocus();
      } else if (p == _TvPanel.numbers) {
        _tvPadFocus.requestFocus();
      } else {
        _tvFocusFirst();
      }
    });
    _tvKeepOpen();
  }

  void _tvClose() {
    _tvHide?.cancel();
    _set(() {
      _tvPanel = _TvPanel.none;
      _tvSubmenu = null;
    });
    _keys.requestFocus();
  }

  void _tvBack() {
    if (_tvPanel == _TvPanel.sidebar && _tvSubmenu != null) {
      final from = _tvSubmenu!;
      _set(() => _tvSubmenu = null);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final row = _tvRowFocus[from];
        if (row != null && row.context != null) {
          row.requestFocus();
        } else {
          _tvFocusFirst();
        }
      });
    } else {
      _tvClose();
    }
  }

  /// The transport hides after a few idle seconds; the side menu stays.
  void _tvKeepOpen() {
    _tvHide?.cancel();
    if (_tvPanel == _TvPanel.transport && !_onTimeline) _tvHide = Timer(const Duration(seconds: 6), _tvClose);
  }

  void _tvFocusFirst() {
    if (!mounted) return;
    final first = _tvSideScope.traversalDescendants.where((n) => n.canRequestFocus).firstOrNull;
    first?.requestFocus();
  }

  // ---- layout ---------------------------------------------------------------

  Widget _buildTv() {
    return Stack(children: [
      Positioned.fill(child: _picture(onTap: _tap)),
      if (_fatal != null) _errorBanner(),
      if (_onMenu && _tvPanel == _TvPanel.none)
        _fade(
          align: Alignment.topRight,
          child: Container(
            margin: const EdgeInsets.all(32),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(30)),
            child: Text(_vcd == null ? 'Menu or Back: options' : 'OK: numbers  ·  ← →: pages  ·  Back: options',
                style: const TextStyle(color: Colors.white, fontSize: 18)),
          ),
        ),
      Positioned(right: 48, bottom: 48, child: _pipOffer(scale: 1.4, key: 'Press OK')),
      Positioned(
        right: 48,
        bottom: 48,
        child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          _skipButton(scale: 1.4),
          if (_skipVisible)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Press OK', style: TextStyle(color: Colors.white70, fontSize: 16)),
            ),
        ]),
      ),
      _tvTransport(),
      if (_vcd != null) Positioned.fill(child: LayoutBuilder(builder: (_, c) => _tvNumbers(c.biggest))),
      _tvSidebar(),
    ]);
  }

  /// Text over the picture with no panel behind it: a soft shadow keeps it
  /// readable on bright scenes.
  static const _tvShadow = [
    Shadow(color: Colors.black87, blurRadius: 10),
    Shadow(color: Colors.black54, blurRadius: 3)
  ];

  Widget _tvTransport() {
    final open = _tvPanel == _TvPanel.transport;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: IgnorePointer(
        ignoring: !open,
        child: AnimatedOpacity(
          opacity: open ? 1 : 0,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeInOut,
          child: FocusScope(
            node: _tvTransportScope,
            child: DecoratedBox(
              // Not a box: a shade that rises from the bottom edge and is
              // gone by the top of the controls.
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [Color(0x66000000), Color(0x00000000)],
                ),
              ),
              child: Padding(
                // Room above the timeline for its chapter tag.
                padding: const EdgeInsets.fromLTRB(56, 72, 56, 32),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    Text(_fmt(_pos), style: const TextStyle(color: Colors.white, fontSize: 20, shadows: _tvShadow)),
                    const SizedBox(width: 20),
                    Expanded(
                      child: _timeline(height: 44, thickness: 6, tagScale: 1.5, focusNode: _tvTimelineFocus),
                    ),
                    const SizedBox(width: 20),
                    Text(_fmt(_dur), style: const TextStyle(color: Colors.white, fontSize: 20, shadows: _tvShadow)),
                  ]),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(child: _tvNowPlaying()),
                    _TvButton(icon: Icons.skip_previous, label: 'Previous chapter', onPressed: () => _chapterStep(-1)),
                    _TvButton(icon: Icons.replay_10, label: 'Back 10 s', onPressed: () => _seek(-10)),
                    _TvButton(
                      icon: _playing ? Icons.pause : Icons.play_arrow,
                      label: _playing ? 'Pause' : 'Play',
                      big: true,
                      focusNode: _tvPlayFocus,
                      onPressed: _togglePause,
                    ),
                    _TvButton(icon: Icons.forward_10, label: 'Forward 10 s', onPressed: () => _seek(10)),
                    _TvButton(icon: Icons.skip_next, label: 'Next chapter', onPressed: () => _chapterStep(1)),
                    // On Android the remote's volume buttons work the
                    // device's own volume: no second one here.
                    Expanded(
                      child: Platform.isAndroid
                          ? const SizedBox()
                          : Align(
                              alignment: Alignment.centerRight,
                              child: _TvVolume(volume: _volume, muted: _muted, onChanged: _setVolume),
                            ),
                    ),
                  ]),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// A Video CD's choices, as on a player's remote. Beside the picture it
  /// stays for as long as a menu is on (OK moves into it).
  Widget _tvNumbers(Size box) {
    final open = _tvPanel == _TvPanel.numbers;
    final fit = _padRoom(box, 0, most: 84);
    final shown = open || fit != null && _menu && _tvPanel == _TvPanel.none;
    final key = fit?.key ?? 76;
    final size = key * 0.8;
    Widget digit(int n) => _TvButton(
        text: '$n', label: '$n', size: size, gap: key * 0.1, focusNode: n == 1 ? _tvPadFocus : null, onPressed: () => _typeDigit(n));
    return Stack(children: [AnimatedPositioned(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      top: 0,
      bottom: 0,
      right: shown ? fit?.edge ?? 40 : -320,
      child: IgnorePointer(
        ignoring: !shown,
        child: ExcludeFocus(
          excluding: !open,
          child: Center(
            child: FocusScope(
              child: Container(
                padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4 + key * 0.1),
                decoration: BoxDecoration(color: const Color(0xCC1C1C1E), borderRadius: BorderRadius.circular(28)),
                child: Column(mainAxisSize: MainAxisSize.min, spacing: key * 0.2, children: [
                  for (final row in const [[1, 2, 3], [4, 5, 6], [7, 8, 9]])
                    Row(mainAxisSize: MainAxisSize.min, children: [for (final n in row) digit(n)]),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    _TvButton(icon: Icons.undo, label: 'Return', size: size, gap: key * 0.1, onPressed: () => _tvDo(() => _nav('prev'))),
                    digit(0),
                    _TvButton(text: 'OK', label: 'OK', size: size, gap: key * 0.1, onPressed: _numberOk),
                  ]),
                ]),
              ),
            ),
          ),
        ),
      ),
    )]);
  }

  Widget _tvSidebar() {
    final open = _tvPanel == _TvPanel.sidebar;
    const width = 460.0;
    return AnimatedPositioned(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      top: 0,
      bottom: 0,
      right: open ? 0 : -width - 20,
      width: width,
      child: IgnorePointer(
        ignoring: !open,
        child: FocusScope(
          node: _tvSideScope,
          child: _tvSideBackdrop(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(36, 48, 28, 32),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                PlayingTitle(widget.disc,
                    centered: true,
                    maxLines: 2,
                    logoSize: const Size(340, 130),
                    style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w700),
                    partStyle: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600)),
                SizedBox(height: logoImage(widget.disc.meta) == null ? 6 : 18),
                SizedBox(
                  width: double.infinity,
                  child: Text(_tvStatusLine(),
                      textAlign: logoImage(widget.disc.meta) == null ? TextAlign.start : TextAlign.center,
                      style: const TextStyle(color: Colors.white70, fontSize: 17)),
                ),
                const SizedBox(height: 24),
                Expanded(child: open ? _tvSidebarList() : const SizedBox()),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  /// The side menu's background: the picture behind it blurred, under a
  /// shade that deepens to black at the screen's right edge.
  Widget _tvSideBackdrop({required Widget child}) {
    return Stack(children: [
      Positioned.fill(
        child: ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            enabled: !AppWindow.videoUnder,
            child: const SizedBox.expand(),
          ),
        ),
      ),
      Positioned.fill(child: CustomPaint(painter: _SideShade(alone: AppWindow.videoUnder))),
      child,
    ]);
  }

  /// Bottom left of the transport: the audio and subtitle languages, then
  /// the chapter.
  Widget _tvNowPlaying() {
    final audio = _audioTracks.where(_audioSelected).firstOrNull;
    final sub = _subTracks.where(_subSelected).firstOrNull;
    const style = TextStyle(color: Colors.white, fontSize: 17, shadows: _tvShadow);
    Widget item(IconData icon, String text) => Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: Colors.white, size: 20, shadows: _tvShadow),
          const SizedBox(width: 6),
          Flexible(child: Text(text, style: style, overflow: TextOverflow.ellipsis)),
        ]);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Wrap(spacing: 18, runSpacing: 4, children: [
        if (audio != null) item(Icons.audiotrack, _audioLine(audio)),
        item(Icons.subtitles_outlined, sub == null ? 'Off' : _subLabel(sub)),
      ]),
      if (_chapterText.isNotEmpty) ...[
        const SizedBox(height: 4),
        Text(_chapterText, maxLines: 1, overflow: TextOverflow.ellipsis, style: style.copyWith(color: Colors.white70)),
      ],
    ]);
  }

  String _tvStatusLine() {
    final kind = _isBluray ? 'Blu-ray' : _isVcd ? 'Video CD' : _isHdDvd ? 'HD DVD' : 'DVD';
    if (_onMenu) return '$kind · Disc menu';
    if (_dur == Duration.zero) return kind;
    return [
      kind,
      if (_chapterText.isNotEmpty) _chapterText,
      '${_fmt(_pos)} / ${_fmt(_dur)}',
    ].join(' · ');
  }

  void _tvDo(VoidCallback f) {
    _tvClose();
    f();
  }

  void _tvSub(String name) {
    _set(() => _tvSubmenu = name);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_tvCheckedFocus.context != null) {
        _tvCheckedFocus.requestFocus();
      } else {
        _tvFocusFirst();
      }
    });
  }

  /// Subtitles are the film's: a disc's menu has none to choose. (A Blu-ray's
  /// pop-up menu is over the film.)
  bool get _tvSubsOk => !_menu || _overFilm;

  Widget _tvSidebarList() {
    final List<Widget> items;
    // (A menu can come up while the subtitles' list is open.)
    switch (_tvSubmenu == 'subs' && !_tvSubsOk ? null : _tvSubmenu) {
      case 'chapters':
        items = [
          _tvHeader('Chapters'),
          for (var i = 0; i < _chapterStarts.length; i++)
            _TvTile(
              label: 'Chapter ${i + 1}',
              detail: [ChapterTimeline.nameOf(_chapterNames, i), _fmt(_chapterStarts[i])].nonNulls.join(' · '),
              checked: i == _chapter,
              focusNode: i == _chapter ? _tvCheckedFocus : null,
              onPressed: () => _tvDo(() => _goToChapter(i)),
            ),
        ];
      case 'audio':
        items = [
          _tvHeader('Audio Track'),
          for (final t in _audioTracks)
            _TvTile(
              label: _audioLabel(t),
              lang: t.lang,
              detail: t.detail.isEmpty ? null : t.detail,
              checked: _audioSelected(t),
              focusNode: _audioSelected(t) ? _tvCheckedFocus : null,
              onPressed: () => _tvDo(() => _pickAudio(t)),
            ),
        ];
      case 'subs':
        items = [
          _tvHeader('Subtitle Track'),
          for (final t in _subTracks)
            _TvTile(
              label: _subLabel(t),
              lang: t.lang,
              badge: (on) => _PlayerScreenState._subBadge(t, height: 18, onLight: on),
              checked: _subSelected(t),
              focusNode: _subSelected(t) ? _tvCheckedFocus : null,
              onPressed: () => _tvDo(() => _pickSubtitle(t)),
            ),
          if (_captionsHidden)
            _TvTile(label: 'Caption style', checked: false, more: true, onPressed: () => _tvDo(_openCaptionStyle)),
        ];
      case 'voice':
        items = [
          _tvHeader('Sound Channel'),
          for (final v in VcdVoice.values)
            _TvTile(
              label: v.label.split(' (').first,
              detail: v == VcdVoice.both ? null : 'Karaoke: usually ${v == VcdVoice.left ? 'the music' : 'with the singer'}',
              checked: v == _voice,
              focusNode: v == _voice ? _tvCheckedFocus : null,
              onPressed: () => _tvDo(() => _pickVoice(v)),
            ),
        ];
      case '3d':
        items = [
          _tvHeader('3D'),
          for (final m in Stereo3d.values)
            _TvTile(
              label: m.label,
              checked: m == _stereo,
              focusNode: m == _stereo ? _tvCheckedFocus : null,
              onPressed: () => _tvDo(() => _pickStereo(m)),
            ),
        ];
      case 'colours':
        items = [
          _tvHeader(_hd != null ? 'A, B, C and D Buttons' : 'Colour Buttons'),
          for (final (name, label, color) in ColourKeys.all)
            _TvTile(
              icon: _hd != null ? Icons.radio_button_unchecked : Icons.circle,
              iconColor: _hd != null ? null : color,
              label: _hd != null ? ColourKeys.letterOf(name) : label,
              focusNode: name == 'red' ? _tvCheckedFocus : null,
              onPressed: () => _tvDo(() => _nav(name)),
            ),
        ];
      case 'angle':
        items = [
          _tvHeader('Camera Angle'),
          for (var a = 1; a <= _angles; a++)
            _TvTile(
              label: 'Angle $a',
              checked: a == _angle,
              focusNode: a == _angle ? _tvCheckedFocus : null,
              onPressed: () => _tvDo(() => _pickAngle(a)),
            ),
        ];
      case 'quality':
        items = [
          _tvHeader('Quality'),
          for (final r in _qualities)
            _TvTile(
              label: rateLabel(r),
              checked: r == _conversion?.rate,
              focusNode: r == _conversion?.rate ? _tvCheckedFocus : null,
              onPressed: () => _tvDo(() => _pickQuality(r)),
            ),
        ];
      default:
        final audio = _audioTracks.where(_audioSelected).firstOrNull;
        final sub = _subTracks.where(_subSelected).firstOrNull;
        items = [
          _TvTile(icon: Icons.play_arrow, flipIcon: true, label: 'Exit Menu', onPressed: _tvClose),
          // DVD remotes: Top Menu = the disc's title menu, Menu = the root
          // menu of what's playing. Blu-ray: Top Menu and Pop-up Menu.
          if (_vcd case final v?) ...[
            _TvTile(icon: Icons.home_outlined, label: 'Disc Menu', onPressed: () => _tvDo(() => _nav('menu'))),
            _TvTile(
              icon: Icons.dialpad,
              label: 'Numbers',
              detail: 'Choose from the disc\'s menu',
              onPressed: () => _tvOpen(_TvPanel.numbers),
            ),
            if (v.canBack) _TvTile(icon: Icons.undo, label: 'Return', onPressed: () => _tvDo(() => _nav('prev'))),
          ],
          if (!_filmAlone && !_isVcd) _TvTile(
            icon: Icons.home_outlined,
            label: 'Top Menu',
            onPressed: () => _tvDo(() => _menuCall(_isBluray ? 'menu' : 'title-menu')),
          ),
          if (!_isBluray && !_filmAlone && !_isVcd)
            _TvTile(
              icon: Icons.menu_book,
              label: 'Root Menu',
              detail: 'The menu of what is playing',
              onPressed: () => _tvDo(() => _menuCall('menu')),
            ),
          // Blu-ray's pop-up menu has no other way in. (The DVD "Chapter
          // Menu" went: the Chapters list does that job.)
          if (_isBluray && !_filmAlone)
            _TvTile(
              icon: Icons.menu_open,
              label: 'Pop-up Menu',
              onPressed: () => _tvDo(() => _nav('popup')),
            ),
          if (_colours)
            _TvTile(
              icon: Icons.settings_remote_outlined,
              label: _hd != null ? 'A, B, C and D Buttons' : 'Colour Buttons',
              detail: 'Used by some discs, often for bookmarks',
              more: true,
              focusNode: _tvRow('colours'),
              onPressed: () => _tvSub('colours'),
            ),
          if (_chapterStarts.length > 1)
            _TvTile(
              icon: Icons.bookmarks_outlined,
              label: 'Chapters',
              detail: _chapterText,
              more: true,
              focusNode: _tvRow('chapters'),
              onPressed: () => _tvSub('chapters'),
            ),
          if (_audioTracks.isNotEmpty)
            _TvTile(
              icon: Icons.audiotrack_outlined,
              label: 'Audio Track',
              detail: audio == null ? null : _audioLine(audio),
              more: true,
              focusNode: _tvRow('audio'),
              onPressed: () => _tvSub('audio'),
            ),
          if (_tvSubsOk && _subTracks.length > 1)
            _TvTile(
              icon: Icons.subtitles_outlined,
              label: 'Subtitle Track',
              detail: sub == null ? 'Off' : _subLabel(sub),
              more: true,
              focusNode: _tvRow('subs'),
              onPressed: () => _tvSub('subs'),
            ),
          if (_isVcd)
            _TvTile(
              icon: Icons.mic_none,
              label: 'Sound Channel',
              detail: _voice.label.split(' (').first,
              more: true,
              focusNode: _tvRow('voice'),
              onPressed: () => _tvSub('voice'),
            ),
          if (_hasAngles)
            _TvTile(
              icon: Icons.switch_video_outlined,
              label: 'Camera Angle',
              detail: 'Angle $_angle of $_angles',
              more: true,
              focusNode: _tvRow('angle'),
              onPressed: () => _tvSub('angle'),
            ),
          if (_has3d)
            _TvTile(
              icon: Icons.threed_rotation,
              label: '3D',
              detail: _stereo.label,
              more: true,
              focusNode: _tvRow('3d'),
              onPressed: () => _tvSub('3d'),
            ),
          if (_hasPip)
            _TvTile(
              icon: _pipIcon,
              label: 'Picture-in-picture',
              detail: _pipOn ? 'On' : 'Off',
              focusNode: _tvRow('pip'),
              onPressed: () => _tvDo(_togglePip),
            ),
          if (_canConvert)
            _TvTile(
              icon: Icons.high_quality_outlined,
              label: 'Quality',
              detail: rateLabel(_conversion?.rate),
              more: true,
              focusNode: _tvRow('quality'),
              onPressed: () => _tvSub('quality'),
            ),
          _TvTile(icon: Icons.eject, label: 'Exit Movie', onPressed: () => Navigator.of(context).pop()),
        ];
    }
    // Keyed by the list shown: switching lists makes new rows, so none keeps
    // the old list's highlight. Built whole (at most 99 chapters), so the
    // playing chapter's row exists to take the focus even when off screen.
    return FocusTraversalGroup(
      key: ValueKey(_tvSubmenu ?? 'main'),
      child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: items)),
    );
  }

  Widget _tvHeader(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(children: [
          const Icon(Icons.chevron_left, color: Colors.white54, size: 28),
          Text(text, style: const TextStyle(color: Colors.white70, fontSize: 20, fontWeight: FontWeight.w600)),
          const Spacer(),
          const Text('Back', style: TextStyle(color: Colors.white38, fontSize: 15)),
        ]),
      );
}

/// A side-menu row: white with dark text when focused, like a TV menu.
class _TvTile extends StatefulWidget {
  const _TvTile(
      {required this.label,
      required this.onPressed,
      this.icon,
      this.iconColor,
      this.flipIcon = false,
      this.detail,
      this.checked,
      this.more = false,
      this.lang,
      this.badge,
      this.focusNode});
  final String label;

  /// A flag before the label (see language_flag.dart). Null: no room for one.
  final String? lang;

  /// After the label; told whether the row is the white one.
  final Widget? Function(bool onLight)? badge;
  final VoidCallback onPressed;
  final IconData? icon;

  /// The same on the white row too.
  final Color? iconColor;
  final String? detail;
  final bool? checked;
  final bool more;
  final FocusNode? focusNode;

  /// Mirror the icon left to right (Exit Menu's left-pointing triangle).
  final bool flipIcon;

  @override
  State<_TvTile> createState() => _TvTileState();
}

class _TvTileState extends State<_TvTile> {
  bool _focus = false;
  FocusNode? _own;
  FocusNode get _node => widget.focusNode ?? (_own ??= FocusNode());

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final on = _focus;
    final fg = on ? Colors.black : Colors.white;
    final name = TextStyle(color: fg, fontSize: 21, fontWeight: FontWeight.w600);
    // Level with the name; beside two lines, simply in the middle.
    Widget beside(Widget w) => (widget.detail ?? '').isEmpty ? BesideText(style: name, child: w) : w;
    return FocusableActionDetector(
      focusNode: _node,
      onFocusChange: (f) {
        setState(() => _focus = f);
        if (f) Scrollable.ensureVisible(context, alignment: 0.5, duration: const Duration(milliseconds: 150));
      },
      mouseCursor: SystemMouseCursors.click,
      actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onPressed())},
      // A row that opens under a resting pointer isn't picked: only a
      // pointer that moves (onHover, not onEnter) moves the selection.
      child: MouseRegion(
        onHover: (_) {
          if (!_node.hasFocus) _node.requestFocus();
        },
        child: GestureDetector(
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            margin: const EdgeInsets.symmetric(vertical: 3),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            decoration: BoxDecoration(
              color: on ? Colors.white : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(children: [
              if (widget.checked != null)
                Padding(
                  padding: const EdgeInsets.only(right: 14),
                  child: Icon(widget.checked! ? Icons.check : null, color: fg, size: 26),
                )
              else if (widget.icon != null)
                Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: Transform.flip(flipX: widget.flipIcon, child: Icon(widget.icon, color: widget.iconColor ?? fg, size: 28)),
                ),
              if (widget.lang case final l?)
                Padding(padding: const EdgeInsets.only(right: 14), child: beside(LanguageFlag(l, height: 22))),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(widget.label, style: name),
                  if (widget.detail != null && widget.detail!.isNotEmpty)
                    Text(widget.detail!,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: on ? Colors.black87 : Colors.white60, fontSize: 15)),
                ]),
              ),
              if (widget.badge?.call(on) case final b?) Padding(padding: const EdgeInsets.only(left: 12), child: beside(b)),
              if (widget.more) Icon(Icons.chevron_right, color: fg, size: 28),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A round transport button that grows a white disc when focused.
class _TvButton extends StatefulWidget {
  const _TvButton({this.icon, this.text, required this.label, required this.onPressed, this.big = false, this.size, this.gap = 8, this.focusNode});
  final IconData? icon;

  /// Instead of an icon.
  final String? text;
  final String label;
  final VoidCallback onPressed;
  final bool big;

  /// Across, and the space at each side; by itself 60, or 80 when [big].
  final double? size;
  final double gap;
  final FocusNode? focusNode;

  @override
  State<_TvButton> createState() => _TvButtonState();
}

class _TvButtonState extends State<_TvButton> {
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final size = widget.size ?? (widget.big ? 80.0 : 60.0);
    return Tooltip(
      message: widget.label,
      child: FocusableActionDetector(
        focusNode: widget.focusNode,
        onFocusChange: (f) => setState(() => _focus = f),
        mouseCursor: SystemMouseCursors.click,
        actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onPressed())},
        child: GestureDetector(
          onTap: widget.onPressed,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: widget.gap),
            child: GlowHere(child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _focus ? Colors.white : Colors.white.withValues(alpha: 0.12),
            ),
            alignment: Alignment.center,
            child: widget.text != null
                ? Text(widget.text!,
                    style: TextStyle(
                        color: _focus ? Colors.black : Colors.white, fontSize: size * 0.4, fontWeight: FontWeight.w600))
                : Icon(widget.icon, size: size * 0.55, color: _focus ? Colors.black : Colors.white),
          )),
          ),
        ),
      ),
    );
  }
}

/// Volume for a remote: focus it, then Left / Right.
class _TvVolume extends StatefulWidget {
  const _TvVolume({required this.volume, required this.muted, required this.onChanged});
  final double volume;
  final bool muted;
  final ValueChanged<double> onChanged;

  @override
  State<_TvVolume> createState() => _TvVolumeState();
}

class _TvVolumeState extends State<_TvVolume> {
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final v = widget.muted ? 0.0 : widget.volume.clamp(0, 100) / 100;
    return Focus(
      onFocusChange: (f) => setState(() => _focus = f),
      onKeyEvent: (_, e) {
        if (e is KeyUpEvent) return KeyEventResult.ignored;
        if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
          widget.onChanged(widget.volume - 5);
          return KeyEventResult.handled;
        }
        if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
          widget.onChanged(widget.volume + 5);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GlowHere(child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: _focus ? Colors.white : Colors.white.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(30),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(v == 0 ? Icons.volume_off : Icons.volume_up, color: _focus ? Colors.black : Colors.white, size: 28),
          const SizedBox(width: 10),
          SizedBox(
            width: 140,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: v.toDouble(),
                minHeight: 6,
                backgroundColor: _focus ? Colors.black12 : Colors.white24,
                color: _focus ? Colors.black : Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 44,
            child: Text('${(v * 100).round()}',
                style: TextStyle(color: _focus ? Colors.black : Colors.white, fontSize: 18)),
          ),
        ]),
      )),
    );
  }
}

/// Black that deepens from left to right, in bands too fine to see. Not a
/// LinearGradient: on Linux with AMD graphics, one this wide turned solid
/// black about a third of the way across.
class _SideShade extends CustomPainter {
  const _SideShade({this.alone = false});

  /// Without the blur (see AppWindow.videoUnder): it fades in from nothing
  /// instead, and is darker.
  final bool alone;

  static const _from = 0x59, _to = 0xFF; // how opaque, at each side

  @override
  void paint(Canvas canvas, Size size) {
    final from = alone ? 0 : _from;
    final bands = _to - from + 1;
    final paint = Paint()..isAntiAlias = false; // no seams between bands
    for (var i = 0; i < bands; i++) {
      final x = i / (bands - 1);
      paint.color = Color.fromARGB(alone ? (_to * (1 - (1 - x) * (1 - x) * (1 - x))).round() : from + i, 0, 0, 0);
      canvas.drawRect(Rect.fromLTRB(size.width * i / bands, 0, size.width * (i + 1) / bands, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_SideShade old) => old.alone != alone;
}
