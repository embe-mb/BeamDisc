part of 'player.dart';

/// TV: nothing over the picture until asked. Up shows the transport
/// (timeline, time, play/pause, ±10 s, chapters, volume); OK (or the Menu /
/// Start button, or Back) opens a translucent side menu with the disc's
/// menus, chapters, tracks and Exit. On a disc menu, OK presses the disc's
/// button, so the side menu is on Menu / Start / Back there.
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
      if (_dirs.containsKey(k)) return _did(() => _nav(_dirs[k]!));
      if (_isSelectKey(k)) return _did(() => _nav('select'));
      return _commonKeys(k);
    }

    if (_isSelectKey(k)) {
      return _did(() => _skipVisible ? _skip() : _tvOpen(_TvPanel.sidebar));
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
            child: const Text('Menu or Back: options', style: TextStyle(color: Colors.white, fontSize: 18)),
          ),
        ),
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
                // The film's title. Today the disc's name; scraped metadata
                // will replace it later.
                Text(widget.disc.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Text(_tvStatusLine(), style: const TextStyle(color: Colors.white70, fontSize: 17)),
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
            child: const SizedBox.expand(),
          ),
        ),
      ),
      const Positioned.fill(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0x59000000), Color(0xA6000000), Color(0xFF000000)],
              stops: [0.0, 0.5, 1.0],
            ),
          ),
        ),
      ),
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
    final kind = _isBluray ? 'Blu-ray' : 'DVD';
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

  Widget _tvSidebarList() {
    final List<Widget> items;
    switch (_tvSubmenu) {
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
              checked: _subSelected(t),
              focusNode: _subSelected(t) ? _tvCheckedFocus : null,
              onPressed: () => _tvDo(() => _pickSubtitle(t)),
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
          if (!_filmAlone) _TvTile(
            icon: Icons.home_outlined,
            label: 'Top Menu',
            onPressed: () => _tvDo(() => _menuCall(_isBluray ? 'menu' : 'title-menu')),
          ),
          if (!_isBluray)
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
              icon: Icons.picture_in_picture_alt,
              label: 'Pop-up Menu',
              onPressed: () => _tvDo(() => _nav('popup')),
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
          if (_subTracks.length > 1)
            _TvTile(
              icon: Icons.subtitles_outlined,
              label: 'Subtitle Track',
              detail: sub == null ? 'Off' : _subLabel(sub),
              more: true,
              focusNode: _tvRow('subs'),
              onPressed: () => _tvSub('subs'),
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
      this.flipIcon = false,
      this.detail,
      this.checked,
      this.more = false,
      this.focusNode});
  final String label;
  final VoidCallback onPressed;
  final IconData? icon;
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
                  child: Transform.flip(flipX: widget.flipIcon, child: Icon(widget.icon, color: fg, size: 28)),
                ),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(widget.label, style: TextStyle(color: fg, fontSize: 21, fontWeight: FontWeight.w600)),
                  if (widget.detail != null && widget.detail!.isNotEmpty)
                    Text(widget.detail!,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: on ? Colors.black54 : Colors.white60, fontSize: 15)),
                ]),
              ),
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
  const _TvButton({required this.icon, required this.label, required this.onPressed, this.big = false, this.focusNode});
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool big;
  final FocusNode? focusNode;

  @override
  State<_TvButton> createState() => _TvButtonState();
}

class _TvButtonState extends State<_TvButton> {
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final size = widget.big ? 80.0 : 60.0;
    return Tooltip(
      message: widget.label,
      child: FocusableActionDetector(
        focusNode: widget.focusNode,
        onFocusChange: (f) => setState(() => _focus = f),
        mouseCursor: SystemMouseCursors.click,
        actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onPressed())},
        child: GestureDetector(
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: size,
            height: size,
            margin: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _focus ? Colors.white : Colors.white.withValues(alpha: 0.12),
            ),
            child: Icon(widget.icon, size: size * 0.55, color: _focus ? Colors.black : Colors.white),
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
      child: AnimatedContainer(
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
      ),
    );
  }
}
