part of 'player.dart';

/// Choosing a lower quality: the server converts the film while it plays
/// (converted.dart). Only the film: the disc's menus need the disc itself.
extension _Convert on _PlayerScreenState {
  /// The number the server knows the playing title by.
  int? get _convertible => _isHdDvd ? _hdTitle : _playlist;

  bool get _canConvert {
    final can = _ability;
    return can != null &&
        can.hd &&
        can.rates.isNotEmpty &&
        !_menu &&
        !_fastPending &&
        _convertible != null &&
        (_conversion != null || (_programme && _dur >= const Duration(minutes: 5)));
  }

  /// The choices: null is the disc as it is.
  List<int?> get _qualities => [null, ...?_ability?.rates];

  Widget _qualityPicker({double iconSize = 24}) => _picker<int>(
        icon: Icons.high_quality_outlined,
        tooltip: 'Quality',
        // 0 for the original: a menu takes null for "nothing chosen".
        items: [for (final r in _qualities) r ?? 0],
        label: (r) => rateLabel(r == 0 ? null : r),
        selected: (r) => r == (_conversion?.rate ?? 0),
        onSelected: (r) => _pickQuality(r == 0 ? null : r),
        iconSize: iconSize,
      );

  Future<void> _pickQuality(int? rate) async {
    if (rate == _conversion?.rate || _switching) return;
    if (rate == null) return _backToOriginal();
    if (!_filmAlone) {
      if (_askingQuality || await _confirmLeavingAuthentic() != true) return;
      // The disc may have gone on to something else meanwhile.
      if (!mounted || !_canConvert || _switching) return;
    }
    await _convert(rate);
  }

  /// The disc's own program doesn't run with a conversion: no menus, no
  /// pop-up menu, nothing else it does during the film.
  Future<bool?> _confirmLeavingAuthentic() async {
    _askingQuality = true;
    try {
      final tv = _ui == UiMode.tv;
      final text = tv ? const TextStyle(fontSize: 22) : null;
      // With a remote or arrow keys, which button is on has to be plain to see.
      final button = ButtonStyle(
        textStyle: tv ? const WidgetStatePropertyAll(TextStyle(fontSize: 22)) : null,
        padding: tv ? const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 28, vertical: 18)) : null,
        side: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.focused) ? const BorderSide(color: Colors.white, width: 3) : null),
      );
      return await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Caution'),
          content: Text('Switching to an alternate quality stream will remove all Authentic Play functionality. Proceed?',
              style: text),
          actions: [
            TextButton(autofocus: true, style: button, onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(style: button, onPressed: () => Navigator.pop(c, true), child: const Text('Yes')),
          ],
        ),
      );
    } finally {
      _askingQuality = false;
    }
  }

  /// Which playlist is playing, for the server. Read from mpv's list of titles.
  Future<void> _findPlaylist() async {
    if (!_isBluray || _conversion != null) return;
    int? found;
    try {
      final list = jsonDecode(await _mpv.getProperty('edition-list'));
      final now = '$_title';
      for (final e in list as List) {
        if (e is Map && '${e['id']}' == now) found = playlistNumber(e['title'] as String? ?? '');
      }
    } catch (_) {}
    if (_conversion == null) _set(() => _playlist = found);
  }

  /// The packets that carry the playing track of [type], or null.
  int? _playingPid(String type) => _mpvTracks
      .where((t) => t['type'] == type && t['selected'] == true)
      .map((t) => (t['src-id'] as num?)?.toInt())
      .firstOrNull;

  /// Play the server's conversion to [rate] from where the film is now. With
  /// [audio] and [sub] other tracks than now; [noSub]: without subtitles.
  Future<void> _convert(int rate, {int? audio, int? sub, bool noSub = false}) async {
    final playlist = _convertible;
    if (_switching || _closing || playlist == null || _fatal != null) return;
    _saveResume();
    final at = _pos;
    final paused = !_playing;
    final old = _conversion;
    final off = noSub || (sub == null && _noSubs);
    _set(() => _switching = true);
    _updateSpinner();
    try {
      final c = await widget.api.convert(widget.disc,
          title: playlist,
          rate: rate,
          audio: audio ?? (old == null ? _playingPid('audio') : old.playingAudio),
          sub: off ? null : sub ?? (old == null ? _playingPid('sub') : old.playingSub));
      if (!mounted || _closing) {
        widget.api.endConversion(c.id).catchError((_) {});
        return;
      }
      if (_hd != null) await _hdLeave();
      _set(() {
        _conversion = c;
        _speed.reset();
        _stalls.newQuality();
        _leftAuthentic = true;
        _wentToFilm = true;
        _chapterStarts = c.chapters;
        _chapters = c.chapters.length;
        _chapter = c.chapterAt(at);
        _angles = 1;
      });
      await _mpv.setProperty('disc-menu', 'no');
      // It has the subtitles chosen, all of them, or none.
      await _mpv.setProperty('sub-forced-events-only', 'no');
      // One piece at a time: a skip shouldn't have the server start twice.
      await _mpv.setProperty('demuxer-lavf-o', 'http_multiple=0');
      await _mpv.setProperty('demuxer-lavf-analyzeduration', '1');
      // About half a minute at the highest rate: more would be wasted when
      // the viewer stops or skips.
      await _mpv.setProperty('demuxer-max-bytes', '${32 << 20}');
      await _mpv.setProperty('demuxer-max-back-bytes', '${16 << 20}');
      await _mpv.setProperty('aid', 'auto');
      // Not by its number: mpv forgets a numbered choice when the next file
      // has other tracks. "auto" takes the only one there is, with the
      // fallback, which is set last so the film still playing keeps its own.
      await _mpv.setProperty('sid', c.playingSub == null ? 'no' : 'auto');
      await _mpv.setProperty('subs-fallback', 'yes');
      await _loadAt(widget.api.base.resolve(c.url).toString(), at, paused: paused);
    } on ApiException catch (e) {
      _toast(e.status == 503
          ? 'The server is already converting as many films as it can. Try again later.'
          : "The quality couldn't be changed: ${e.message}");
    } finally {
      if (mounted) {
        _set(() => _switching = false);
        _updateSpinner();
      }
    }
  }

  /// Load [url] and start at [at].
  Future<void> _loadAt(String url, Duration at, {required bool paused}) async {
    _lost = false;
    bool gone() => !mounted || _fatal != null || _lost;
    await loadDisc(_mpv, url, widget.api.authHeaders, start: at);
    if (paused) await _mpv.setProperty('pause', 'yes');
    await waitForProperty(_mpv, 'time-pos', (v) => v.isEmpty, const Duration(seconds: 2), cancelled: gone, orMissing: true);
    await waitForProperty(_mpv, 'time-pos', (v) => double.tryParse(v) != null, const Duration(minutes: 1), cancelled: gone);
  }

  /// Stop using the conversion: what comes next plays from the disc.
  Future<void> _leaveConversion() async {
    final c = _conversion;
    if (c == null) return;
    _set(() => _conversion = null);
    _speed.reset();
    _stalls.newQuality();
    widget.api.endConversion(c.id).catchError((_) {});
    await _mpv.setProperty('subs-fallback', 'no');
    await _mpv.setProperty('demuxer-lavf-o', '');
    await _mpv.setProperty('demuxer-lavf-analyzeduration', '0');
    await _mpv.setProperty('demuxer-max-bytes', '${128 << 20}');
    await _mpv.setProperty('demuxer-max-back-bytes', '${128 << 20}');
    await _mpv.setProperty('aid', 'auto');
    await _mpv.setProperty('sid', 'auto');
    // mpv may report the same values as before the conversion.
    for (final p in ['chapter', 'chapters', 'chapter-list', 'disc-angles', 'disc-angle', 'track-list']) {
      _seen.remove(p);
    }
  }

  /// The film from the disc again, from the same place and with the same
  /// tracks. Its menus stay off until they're asked for, as after Fast Play.
  Future<void> _backToOriginal() async {
    final c = _conversion;
    if (_switching || _closing || c == null || _fatal != null) return;
    _saveResume();
    final at = _pos;
    final paused = !_playing;
    final sub = _subsOff ? null : c.playingSub;
    _set(() => _switching = true);
    _updateSpinner();
    try {
      await _leaveConversion();
      await _mpv.setProperty('disc-menu', 'no');
      if (_isHdDvd) {
        await _loadAt(widget.api.hdDvdTitleUrl(widget.disc, _hdTitle), at, paused: paused);
      } else {
        await _mpv.setProperty('options/edition', '$_title');
        await _loadAt(widget.api.imageUrl(widget.disc), at, paused: paused);
      }
      if (!mounted) return;
      for (final (type, option, pid) in [('audio', 'aid', c.playingAudio), ('sub', 'sid', sub)]) {
        final id = await _trackFor(type, pid);
        if (id != null) {
          await _mpv.setProperty(option, id);
        } else if (type == 'sub') {
          await _turnSubsOff();
        }
      }
    } finally {
      if (mounted) {
        _set(() => _switching = false);
        _updateSpinner();
      }
    }
  }

  /// mpv's number for the disc's track in packets [pid].
  Future<String?> _trackFor(String type, int? pid) async {
    if (pid == null) return null;
    try {
      final list = jsonDecode(await _mpv.getProperty('track-list')) as List;
      for (final t in list) {
        if (t is Map && t['type'] == type && (t['src-id'] as num?)?.toInt() == pid) return '${t['id']}';
      }
    } catch (_) {}
    return null;
  }

  /// The converted film has ended, or the conversion broke off.
  void _conversionEnded() {
    if (_switching || _closing || _conversion == null) return;
    if (_dur - _pos > const Duration(seconds: 10)) {
      _toast("The conversion stopped, so the film goes on in its original quality.");
      _backToOriginal();
    } else {
      _filmEnded();
    }
  }

  /// The conversion couldn't be played at all (any more): the disc still can.
  Future<void> _conversionLost() async {
    if (_lost) return;
    _lost = true; // ends the wait for its first picture
    while (_switching) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (!mounted || _closing) return;
    }
    if (!mounted || _closing || _conversion == null) return;
    _toast("The conversion stopped, so the film goes on in its original quality.");
    await _backToOriginal();
  }

  /// Every few seconds: the server may have been restarted since.
  Future<void> _checkConversion() async {
    final c = _conversion;
    if (c == null || _switching || _closing || _fatal != null) return;
    try {
      if (await widget.api.conversionLives(c.id)) return;
    } catch (_) {
      return; // no connection just now
    }
    if (!mounted || _switching || _closing || !identical(c, _conversion)) return;
    await _convert(c.rate);
  }

  Future<void> _measureSpeed() async {
    if (_fatal != null || _switching || (!_playing && !_waitingForData)) return;
    if (_menu || !_voConfigured) return _speed.reset();
    try {
      _speed.add((double.tryParse(await _mpv.getProperty('cache-speed')) ?? 0) * 8);
    } catch (_) {}
  }

  /// The connection is too slow for what's playing: say so, and offer a
  /// quality it can carry.
  void _tellSlow() {
    int? rate;
    if (_canConvert) {
      rate = suggestRate(_ability!.rates, _speed.average, now: _conversion?.rate);
    }
    final r = rate;
    if (r == null) return _toast(slowConnectionText, const Duration(seconds: 8));
    // A remote can't reach a button in a message.
    if (_ui == UiMode.tv) {
      return _toast('$slowConnectionText Choose a lower Quality in the side menu.', const Duration(seconds: 8));
    }
    _toast(slowConnectionText, const Duration(seconds: 12),
        SnackBarAction(label: 'Switch to $r Mbit/s', onPressed: () => _pickQuality(r)));
  }
}
