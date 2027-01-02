part of 'player.dart';

/// Which side of the sound is on. Karaoke discs have the music alone on one
/// side and the music with the singer on the other.
enum VcdVoice {
  both('Both channels', ''),
  left('Left channel only (karaoke: usually the music)', 'lavfi=[pan=stereo|c0=c0|c1=c0]'),
  right('Right channel only (karaoke: usually with the singer)', 'lavfi=[pan=stereo|c0=c1|c1=c1]');

  const VcdVoice(this.label, this.filter);
  final String label;
  final String filter;
}

final _digits = {
  for (final (i, (a, b)) in const [
    (LogicalKeyboardKey.digit0, LogicalKeyboardKey.numpad0),
    (LogicalKeyboardKey.digit1, LogicalKeyboardKey.numpad1),
    (LogicalKeyboardKey.digit2, LogicalKeyboardKey.numpad2),
    (LogicalKeyboardKey.digit3, LogicalKeyboardKey.numpad3),
    (LogicalKeyboardKey.digit4, LogicalKeyboardKey.numpad4),
    (LogicalKeyboardKey.digit5, LogicalKeyboardKey.numpad5),
    (LogicalKeyboardKey.digit6, LogicalKeyboardKey.numpad6),
    (LogicalKeyboardKey.digit7, LogicalKeyboardKey.numpad7),
    (LogicalKeyboardKey.digit8, LogicalKeyboardKey.numpad8),
    (LogicalKeyboardKey.digit9, LogicalKeyboardKey.numpad9),
  ].indexed) ...{a: i, b: i},
};

/// A Video CD played with its menus (vcd_menu.dart says what comes when): each
/// thing they play is a file of its own to mpv.
extension _VcdPlay on _PlayerScreenState {
  void _setUpVcd(VcdProgram program) {
    _vcd = VcdMenu(program,
        play: _playVcdItem,
        replay: () => _mpv.command(['seek', '0', 'absolute']),
        finished: _leaveNow,
        position: () => _pos);
    // What the disc opens with stays bare, as on a DVD.
    _hideControls();
  }

  /// Where it is in the whole film, and how long that is. The menus play it in
  /// pieces.
  Duration get _filmPos => _vcd == null ? _pos : (_vcd!.program.items[_vcd!.item]?.at ?? Duration.zero) + _pos;
  Duration get _filmDur => _vcd == null ? _dur : _vcd!.program.length;

  Future<void> _playVcdItem(int item) async {
    if (!mounted || _closing) return;
    // Controls that led to a menu don't stay over it.
    if (_vcd!.onMenu && !_menu) _hideControls();
    _set(() {
      _menu = _vcd!.onMenu;
      _pos = _drawnPos = Duration.zero;
      if (_menu) _menuSeen = true;
    });
    _seen.remove('eof-reached');
    await loadDisc(_mpv, widget.api.vcdItemUrl(widget.disc, item), widget.api.authHeaders);
  }

  Future<void> _vcdItemEnded() async {
    final item = _vcd!.item;
    // The end of what was on before a button was pressed doesn't count.
    if (await _mpv.getProperty('path') != widget.api.vcdItemUrl(widget.disc, item)) return;
    if (mounted && !_closing && _vcd!.item == item) _vcd!.itemEnded();
  }

  /// Something pressed, in the words of a disc menu.
  void _vcdNav(String action, [Offset? at]) {
    final v = _vcd!;
    if (action == 'mouse-move') return;
    if (action == 'mouse-click') {
      if (at == null || !v.click(at.dx, at.dy)) _controls ? _hideControls() : _showControls();
      return;
    }
    final ok = switch (action) {
      'left' || 'up' => v.previous(),
      'right' || 'down' => v.next(),
      'select' => v.enter(),
      'prev' => v.back(),
      'menu' || 'title-menu' || 'popup' => v.menu(),
      _ => false,
    };
    if (!ok) return _osd(Icons.block);
    // Also from one menu to another, except when leafing through its pages.
    if (v.onMenu && const {'select', 'prev', 'menu', 'title-menu', 'popup'}.contains(action)) _hideControls();
  }

  /// A digit of a choice's number. It counts at once when no longer number
  /// could follow, and else after a moment.
  void _typeDigit(int n) {
    final v = _vcd!;
    _typedTimer?.cancel();
    _typed += '$n';
    if (_typed.length > 3) _typed = '$n';
    _osdTimer?.cancel();
    _set(() {
      _typedShown = _typed;
      _osdShown = true;
    });
    if (v.more(_typed)) {
      _awaitDigit();
    } else {
      _chooseTyped();
    }
  }

  /// Time for another digit. Longer on the TV's pad, where the next one has to
  /// be walked to; each step there starts it again.
  void _awaitDigit() {
    _typedTimer?.cancel();
    _typedTimer = Timer(Duration(milliseconds: _tvPanel == _TvPanel.numbers ? 3000 : 1500), _chooseTyped);
  }

  void _dropTyped() {
    _typedTimer?.cancel();
    _typed = '';
    _set(() => _osdShown = false);
  }

  void _chooseTyped() {
    final n = int.tryParse(_typed);
    _typed = '';
    if (!mounted || n == null) return;
    if (!_vcd!.number(n)) return _osd(Icons.block);
    _closeNumbers();
    _osdTimer = Timer(const Duration(milliseconds: 900), () => _set(() => _osdShown = false));
  }

  /// The number pad's key size, for it to stand in the black bar beside the
  /// picture (or under it, on a phone held upright), and how far from the
  /// screen's edge that puts it; null: there's no room, so it would cover the
  /// picture. [safe]: what the screen's edge keeps for itself (a camera).
  ({double key, double edge})? _padRoom(Size box, double safe, {double most = 64}) {
    final r = _pictureRect(box);
    final under = box.height > box.width;
    final room = (under ? box.height - r.bottom : box.width - r.right) - safe;
    // Three keys across or four down, the panel's own edge, and air around it.
    final n = under ? 4 : 3;
    final key = min(min((room - 20) / n, ((under ? box.width : box.height) - 40) / (under ? 3 : 4)), most);
    if (key < 40) return null;
    return (key: key, edge: safe + (room - n * key - 8) / 2);
  }

  void _closeNumbers() {
    _set(() => _numberPad = false);
    if (_tvPanel == _TvPanel.numbers) _tvClose();
  }

  /// OK on the number pad: the number typed so far, at once, or else the
  /// disc's own choice.
  void _numberOk() {
    _typedTimer?.cancel();
    if (_typed.isNotEmpty) return _chooseTyped();
    _closeNumbers();
    _nav('select');
  }

  void _pickVoice(VcdVoice v) {
    _set(() => _voice = v);
    _mpv.setProperty('af', v.filter);
  }

  Widget _voicePicker({double iconSize = 20}) => _picker<VcdVoice>(
        icon: Icons.mic_none,
        tooltip: 'Left or right channel (karaoke)',
        items: VcdVoice.values,
        label: (v) => v.label,
        selected: (v) => v == _voice,
        onSelected: _pickVoice,
        iconSize: iconSize,
      );

  Widget _digitButton(String text, String tip, VoidCallback onPressed, {double width = 28, bool lit = false}) => Tooltip(
        message: tip,
        child: SizedBox(
          width: width,
          height: 32,
          child: TextButton(
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              foregroundColor: Colors.white,
              backgroundColor: lit ? Colors.white12 : null,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
              textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            onPressed: () {
              // Before, not after: what it does may hide them.
              _showControls();
              onPressed();
            },
            child: Text(text),
          ),
        ),
      );

  /// The bar's buttons for the menus: numbers as on a player's remote.
  List<Widget> _vcdButtons() => [
        for (var n = 1; n <= 4; n++) _digitButton('$n', 'Choose $n (key $n)', () => _typeDigit(n)),
        _digitButton('\u2026', 'All numbers', () => _set(() => _numberPad = !_numberPad), lit: _numberPad),
      ];

  /// 0 to 9 over the picture, for numbers past the bar's.
  Widget _numberPadPanel() => Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(color: const Color(0xE61C1C1E), borderRadius: BorderRadius.circular(10)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (final n in const [1, 2, 3, 4, 5, 6, 7, 8, 9, 0])
            _digitButton('$n', '$n', () => _typeDigit(n), width: 40),
        ]),
      );
}
