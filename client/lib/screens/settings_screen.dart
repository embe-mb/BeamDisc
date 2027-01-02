import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../api.dart';
import '../licenses.dart';
import '../metadata/matcher.dart';
import '../metadata/fanart.dart';
import '../metadata/tmdb.dart';
import '../android_video.dart';
import '../captions.dart';
import '../widgets/caption_view.dart';
import '../settings.dart';
import '../input/arrow_focus.dart';
import '../widgets/controls_guide.dart';
import '../picture_quality.dart';
import '../window.dart';
import 'accounts.dart';
import 'credits.dart';
import 'libraries.dart';

/// Every setting, in sections. Changes are kept as a draft until Save;
/// Libraries and Users open their own pages and save as they go.
///
/// Pops with true if the libraries changed (the shelf then waits for the
/// scan).
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.api, required this.ui});
  final BeamDiscApi api;

  /// The interface the page is shown in (TV gets larger text).
  final UiMode ui;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

/// One snapshot of the settings this page edits.
class _Draft {
  UiMode ui = UiMode.auto;
  bool fullScreen = false;
  int uiSize = 0;
  bool titles = false;
  NavDevice nav = NavDevice.keyboardMouse;
  bool skipButton = true;
  bool pipNotice = false;
  Stereo3d stereo3d = Stereo3d.off;
  bool swapEyes = false;
  bool rememberVolume = true;
  Deinterlace deinterlace = Deinterlace.auto;
  PictureQuality quality = PictureQuality.high;
  FilmLook filmLook = FilmLook.off;

  /// See [QualityPrefs.neuralLimit]: shown, not edited.
  double? neuralLimit;
  bool matchRefresh = false;
  bool smoothMotion = true;
  bool hdr = true;
  SubColor subColor = SubColor.disc;
  double subScale = 1.0;
  int subRaise = 0;
  bool closedCaptions = false;
  CaptionStyle captionStyle = const CaptionStyle();
  DiscLanguage menuLang = DiscLanguage.english;
  DiscLanguage audioLang = DiscLanguage.english;
  DiscLanguage subLang = DiscLanguage.english;
  bool autoMatch = true;
  bool discDb = false;
  String tmdbKey = '';
  String fanartKey = '';

  static Future<_Draft> load() async => _Draft()
    ..ui = await InterfacePrefs.mode()
    ..fullScreen = await WindowPrefs.fullScreen()
    ..uiSize = await InterfacePrefs.size()
    ..titles = await InterfacePrefs.titlesUnderPosters()
    ..nav = await NavigationPrefs.device()
    ..skipButton = await PlayerPrefs.skipButton()
    ..pipNotice = await PlayerPrefs.pipNotice()
    ..stereo3d = await PlayerPrefs.stereo3d()
    ..swapEyes = await PlayerPrefs.swapEyes()
    ..rememberVolume = await PlayerPrefs.rememberVolume()
    ..deinterlace = await VideoPrefs.deinterlace()
    ..quality = await QualityPrefs.dvd()
    ..filmLook = await QualityPrefs.filmLook()
    ..neuralLimit = await QualityPrefs.neuralLimit()
    ..matchRefresh = await VideoPrefs.matchRefresh()
    ..smoothMotion = await VideoPrefs.smoothMotion()
    ..hdr = await VideoPrefs.hdr()
    ..subColor = await SubtitlePrefs.color()
    ..subScale = await SubtitlePrefs.scale()
    ..subRaise = await SubtitlePrefs.raise()
    ..closedCaptions = await PlaybackPrefs.closedCaptions()
    ..captionStyle = await CaptionStyle.load()
    ..menuLang = await LanguagePrefs.menus()
    ..audioLang = await LanguagePrefs.audio()
    ..subLang = await LanguagePrefs.subtitles()
    ..autoMatch = await MetadataPrefs.autoMatch()
    ..discDb = await MetadataPrefs.discDb()
    ..tmdbKey = await MetadataPrefs.tmdbKey()
    ..fanartKey = await MetadataPrefs.fanartKey();

  Future<void> save() async {
    await InterfacePrefs.setMode(ui);
    await WindowPrefs.setFullScreen(fullScreen);
    await InterfacePrefs.setSize(uiSize);
    await InterfacePrefs.setTitlesUnderPosters(titles);
    await NavigationPrefs.setDevice(nav);
    await PlayerPrefs.setSkipButton(skipButton);
    await PlayerPrefs.setPipNotice(pipNotice);
    await PlayerPrefs.setStereo3d(stereo3d);
    await PlayerPrefs.setSwapEyes(swapEyes);
    await PlayerPrefs.setRememberVolume(rememberVolume);
    await VideoPrefs.setDeinterlace(deinterlace);
    await QualityPrefs.setDvd(quality);
    await QualityPrefs.setFilmLook(filmLook);
    await VideoPrefs.setMatchRefresh(matchRefresh);
    await VideoPrefs.setSmoothMotion(smoothMotion);
    await VideoPrefs.setHdr(hdr);
    await SubtitlePrefs.setColor(subColor);
    await SubtitlePrefs.setScale(subScale);
    await SubtitlePrefs.setRaise(subRaise);
    await PlaybackPrefs.setClosedCaptions(closedCaptions);
    await captionStyle.save();
    await LanguagePrefs.setMenus(menuLang);
    await LanguagePrefs.setAudio(audioLang);
    await LanguagePrefs.setSubtitles(subLang);
    await MetadataPrefs.setAutoMatch(autoMatch);
    await MetadataPrefs.setDiscDb(discDb);
    await MetadataPrefs.setTmdbKey(tmdbKey);
    await MetadataPrefs.setFanartKey(fanartKey);
  }

  _Draft copy() => _Draft()
    ..ui = ui
    ..fullScreen = fullScreen
    ..uiSize = uiSize
    ..titles = titles
    ..nav = nav
    ..skipButton = skipButton
    ..pipNotice = pipNotice
    ..stereo3d = stereo3d
    ..swapEyes = swapEyes
    ..rememberVolume = rememberVolume
    ..deinterlace = deinterlace
    ..quality = quality
    ..filmLook = filmLook
    ..neuralLimit = neuralLimit
    ..matchRefresh = matchRefresh
    ..smoothMotion = smoothMotion
    ..hdr = hdr
    ..subColor = subColor
    ..subScale = subScale
    ..subRaise = subRaise
    ..closedCaptions = closedCaptions
    ..captionStyle = captionStyle
    ..menuLang = menuLang
    ..audioLang = audioLang
    ..subLang = subLang
    ..autoMatch = autoMatch
    ..discDb = discDb
    ..tmdbKey = tmdbKey
    ..fanartKey = fanartKey;

  bool same(_Draft o) =>
      ui == o.ui &&
      fullScreen == o.fullScreen &&
      uiSize == o.uiSize &&
      titles == o.titles &&
      nav == o.nav &&
      skipButton == o.skipButton &&
      pipNotice == o.pipNotice &&
      stereo3d == o.stereo3d &&
      swapEyes == o.swapEyes &&
      rememberVolume == o.rememberVolume &&
      deinterlace == o.deinterlace &&
      quality == o.quality &&
      filmLook == o.filmLook &&
      matchRefresh == o.matchRefresh &&
      smoothMotion == o.smoothMotion &&
      hdr == o.hdr &&
      subColor == o.subColor &&
      subScale == o.subScale &&
      subRaise == o.subRaise &&
      closedCaptions == o.closedCaptions &&
      captionStyle == o.captionStyle &&
      menuLang == o.menuLang &&
      audioLang == o.audioLang &&
      subLang == o.subLang &&
      autoMatch == o.autoMatch &&
      discDb == o.discDb &&
      tmdbKey.trim() == o.tmdbKey.trim() &&
      fanartKey.trim() == o.fanartKey.trim();
}

class _SettingsScreenState extends State<SettingsScreen> {
  _Draft? _saved;
  _Draft? _d;
  final _key = TextEditingController();
  final _fanartKey = TextEditingController();
  bool _saving = false;
  bool _librariesChanged = false;
  int? _libraryCount;
  int? _userCount;

  bool get _dirty => _d != null && !_d!.same(_saved!);
  bool get _admin => widget.api.isAdmin;
  bool get _phone => Platform.isAndroid || Platform.isIOS;

  /// An Android TV device: it can switch its refresh rate (see below).
  bool _television = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _television = await androidIsTelevision();
    final d = await _Draft.load();
    if (!mounted) return;
    setState(() {
      _saved = d;
      _d = d.copy();
      _key.text = d.tmdbKey;
      _fanartKey.text = d.fanartKey;
    });
    _counts();
  }

  Future<void> _counts() async {
    if (!_admin) return;
    try {
      final l = await widget.api.libraries();
      final u = await widget.api.users();
      if (mounted) {
        setState(() {
          _libraryCount = l.length;
          _userCount = u.length;
        });
      }
    } on ApiException {
      // The tiles just don't show a count.
    }
  }

  void _edit(void Function(_Draft d) f) => setState(() => f(_d!));

  /// The button guide for [n], labelled for the layout chosen on this page
  /// (Automatic as it works out on this device).
  Future<void> _guide(NavDevice n) async {
    var ui = _d!.ui;
    if (ui == UiMode.auto) ui = Platform.isAndroid || Platform.isIOS ? UiMode.mobile : UiMode.desktop;
    if (!mounted) return;
    await showControlsGuide(context, n, ui);
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    await _d!.save();
    await AppWindow.applySetting();
    if (!mounted) return;
    Navigator.pop(context, _librariesChanged);
  }

  /// Leaving with unsaved changes: ask first.
  Future<void> _leave() async {
    if (!_dirty) return Navigator.pop(context, _librariesChanged);
    final pick = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save your changes?'),
        content: const Text('You changed some settings but haven\'t saved them.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'discard'), child: const Text('Discard')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Keep editing')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Save')),
        ],
      ),
    );
    if (!mounted) return;
    if (pick == 'save') return _save();
    if (pick == 'discard') Navigator.pop(context, _librariesChanged);
  }

  Future<void> _openLibraries() async {
    final changed = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => LibrariesScreen(api: widget.api)));
    if (changed == true) _librariesChanged = true;
    _counts();
  }

  /// Read everything on the server again, and look up film information again
  /// for discs that found none before.
  Future<void> _forceRescan() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Force rescan?'),
        content: const Text(
            'The server reads every library folder and disc image again instead of trusting what it saw before, '
            'so moved, renamed or replaced discs show up as they are now. Discs that found no film information '
            'are looked up again.\n\nIt can take a few minutes on a large library. You can keep using BeamDisc meanwhile; '
            'the activity button shows how it\'s going.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(autofocus: true, onPressed: () => Navigator.pop(context, true), child: const Text('Rescan')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    String message;
    try {
      final started = await widget.api.rescan(full: true);
      AutoMatcher.retryNext = true;
      _librariesChanged = true;
      message = started
          ? 'Rescanning. The shelf updates as it goes.'
          : 'A scan is already running. Try again when it has finished.';
    } on ApiException catch (e) {
      message = e.message;
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openUsers() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ManageUsersScreen(api: widget.api)));
    _counts();
  }

  @override
  void dispose() {
    _key.dispose();
    _fanartKey.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final page = PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Settings'),
          leading: BackButton(onPressed: _leave),
        ),
        body: _d == null
            ? const Center(child: CircularProgressIndicator())
            : Column(children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
                    children: [
                      for (final s in _sections())
                        Center(
                          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 900), child: s),
                        ),
                    ],
                  ),
                ),
                _saveBar(),
              ]),
      ),
    );
    final mq = MediaQuery.of(context);
    return MediaQuery(
      // "Directional": Up and Down go past a slider instead of moving it.
      data: mq.copyWith(
          navigationMode: NavigationMode.directional,
          textScaler: widget.ui == UiMode.tv ? const TextScaler.linear(1.25) : mq.textScaler),
      child: CenteredFocus(child: page),
    );
  }

  Widget _saveBar() {
    final t = Theme.of(context);
    return Material(
      color: t.colorScheme.surfaceContainer,
      elevation: 6,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: SizedBox(
                width: double.infinity,
                height: 52,
                // Nothing to save: the arrows stop at the last setting. (They'd
                // land on a greyed-out button too, where nothing shows it.)
                child: ExcludeFocus(
                    excluding: !_dirty,
                    child: FilledButton.icon(
                  onPressed: _dirty && !_saving ? _save : null,
                  icon: _saving
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.check),
                  label: Text(_dirty ? 'Save' : 'No changes to save', style: const TextStyle(fontSize: 17)),
                )),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _sections() {
    final d = _d!;
    final small = Theme.of(context).textTheme.bodySmall;
    return [
      _Section(icon: Icons.tv_outlined, title: 'Interface', children: [
        const _Label('Layout'),
        Choices<UiMode>(
          value: _phone && d.ui != UiMode.tv ? UiMode.mobile : d.ui,
          onChanged: (v) => v == null ? null : _edit((d) => d.ui = v),
          child: Column(children: [
            // Phones, tablets and TV boxes: Mobile or TV only.
            if (!_phone) const RadioListTile(value: UiMode.auto, title: Text('Automatic')),
            const RadioListTile(value: UiMode.mobile, title: Text('Mobile')),
            if (!_phone) const RadioListTile(value: UiMode.desktop, title: Text('Desktop')),
            const RadioListTile(value: UiMode.tv, title: Text('TV')),
          ]),
        ),
        if (AppWindow.supported && (d.ui == UiMode.desktop || d.ui == UiMode.auto)) ...[
          const _Label('Window'),
          Choices<bool>(
            value: d.fullScreen,
            onChanged: (v) => v == null ? null : _edit((d) => d.fullScreen = v),
            child: const Column(children: [
              RadioListTile(value: false, title: Text('Windowed')),
              RadioListTile(value: true, title: Text('Fullscreen')),
            ]),
          ),
        ],
        // Mobile follows the phone's own display scaling.
        if (!(_phone ? d.ui != UiMode.tv : d.ui == UiMode.mobile)) ...[
          const _Label('Size'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: DropdownButtonFormField<int>(
              initialValue: d.uiSize,
              isExpanded: true,
              decoration: const InputDecoration(border: OutlineInputBorder()),
              items: [
                const DropdownMenuItem(value: 0, child: Text('Automatic (fit the display)')),
                for (final p in const [75, 100, 125, 150, 175, 200, 250])
                  DropdownMenuItem(value: p, child: Text('$p%')),
              ],
              onChanged: (v) => v == null ? null : _edit((d) => d.uiSize = v),
            ),
          ),
        ],
        const _Label('Shelf'),
        SwitchListTile(
          value: d.titles,
          onChanged: (v) => _edit((d) => d.titles = v),
          title: const Text('Show titles under the posters'),
          subtitle: const Text('With DVD and Blu-ray tags beside the year, in place of the banner across the top. '
              'An orange tag with a lock means the disc is still encrypted.'),
        ),
      ]),
      _Section(icon: Icons.sports_esports_outlined, title: 'Navigation', children: [
        Choices<NavDevice>(
          value: d.nav,
          onChanged: (v) => v == null ? null : _edit((d) => d.nav = v),
          child: Column(children: [
            for (final n in NavDevice.values)
              RowWithButtons(
                row: ListTile(
                  leading: Radio<NavDevice>(value: n),
                  title: Text(n.label),
                  onTap: () => _edit((d) => d.nav = n),
                ),
                buttons: [
                  if (n == d.nav)
                    IconButton(
                      tooltip: 'How to use a ${n.label.toLowerCase()}',
                      icon: Icon(Icons.info_outline, color: Theme.of(context).colorScheme.primary),
                      onPressed: () => _guide(n),
                    ),
                ],
              ),
          ]),
        ),
      ]),
      _Section(icon: Icons.album_outlined, title: 'Playback', children: [
        SwitchListTile(
          value: d.skipButton,
          onChanged: (v) => _edit((d) => d.skipButton = v),
          title: const Text('Offer a Skip button'),
          subtitle: const Text('During warnings, trailers and logos before the menu. When off, skip the way '
              'you would on a disc player: Right or Next on a remote or keyboard, or a click.'),
        ),
        SwitchListTile(
          value: d.pipNotice,
          onChanged: (v) => _edit((d) => d.pipNotice = v),
          title: const Text('Point out picture-in-picture'),
          subtitle: const Text('Some Blu-rays have a small second video to watch over the film. When one has '
              'something to show, a button offers it for a few seconds. When off, turn it on from the '
              'player controls or the disc\'s own menu.'),
        ),
        const _Label('3D Blu-rays'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: DropdownButtonFormField<Stereo3d>(
            initialValue: d.stereo3d,
            isExpanded: true,
            decoration: InputDecoration(
                border: const OutlineInputBorder(), helperText: d.stereo3d.note, helperMaxLines: 3),
            items: [for (final m in Stereo3d.values) DropdownMenuItem(value: m, child: Text(m.label))],
            onChanged: (v) => v == null ? null : _edit((d) => d.stereo3d = v),
          ),
        ),
        if (d.stereo3d != Stereo3d.off)
          SwitchListTile(
            value: d.swapEyes,
            onChanged: (v) => _edit((d) => d.swapEyes = v),
            title: const Text('Swap the eyes'),
            subtitle: const Text('If near things look far away, or 3D is uncomfortable to watch'),
          ),
        // Android keeps the volume itself, for each speaker and headset.
        if (!Platform.isAndroid)
          SwitchListTile(
            value: d.rememberVolume,
            onChanged: (v) => _edit((d) => d.rememberVolume = v),
            title: const Text('Remember the volume'),
            subtitle: const Text('Start each film at the volume the last one ended at'),
          ),
        const _Label('Disc languages'),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text('What a disc is told when it asks for your language. Discs that have it start '
              'with it. The rest play as usual.'),
        ),
        for (final (label, value, change) in [
          ('Menus', d.menuLang, (DiscLanguage v) => _edit((d) => d.menuLang = v)),
          ('Audio', d.audioLang, (DiscLanguage v) => _edit((d) => d.audioLang = v)),
          ('Subtitles', d.subLang, (DiscLanguage v) => _edit((d) => d.subLang = v)),
        ])
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: DropdownButtonFormField<DiscLanguage>(
              initialValue: value,
              isExpanded: true,
              decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
              items: [for (final l in DiscLanguage.values) DropdownMenuItem(value: l, child: Text(l.label))],
              onChanged: (v) => v == null ? null : change(v),
            ),
          ),
      ]),
      _Section(icon: Icons.monitor_outlined, title: 'Picture', children: [
        const _Label('DVD and VCD picture quality'),
        Choices<PictureQuality>(
          value: d.quality,
          onChanged: (v) => v == null ? null : _edit((d) => d.quality = v),
          child: Column(children: [
            const RadioListTile(value: PictureQuality.standard, title: Text('Standard'),
                subtitle: Text('Plain scaling. Uses the least power')),
            const RadioListTile(value: PictureQuality.high, title: Text('High'),
                subtitle: Text('Sharper scaling, and smoother skies and shadows')),
            RadioListTile(value: PictureQuality.best, title: const Text('Best'),
                subtitle: Text('Also redraws edges with a small neural network. '
                    '${Platform.isAndroid ? 'Needs a fast phone or TV box, and uses more battery' : 'Needs a graphics card, or a recent laptop'}. '
                    'Drops back to High where it would stutter')),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text('The larger the picture, the more it helps. If playback stutters, choose a lower one.', style: small),
        ),
        if (d.quality == PictureQuality.best && d.neuralLimit != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
                d.neuralLimit! > 40
                    ? 'On this device Best is used for films. Interlaced DVDs (TV shows, concerts) play at High, '
                        "because its graphics chip can't keep up with them."
                    : "This device's graphics chip can't keep up with Best, so DVDs play at High.",
                style: small),
          ),
        const _Label('Film look for DVDs and VCDs'),
        Choices<FilmLook>(
          value: d.filmLook,
          onChanged: (v) => v == null ? null : _edit((d) => d.filmLook = v),
          child: const Column(children: [
            RadioListTile(value: FilmLook.off, title: Text('Off'),
                subtitle: Text('The picture as it is on the disc')),
            RadioListTile(value: FilmLook.light, title: Text('Light'),
                subtitle: Text('A little sharpening and fine film grain, which can make low resolution less noticeable')),
            RadioListTile(value: FilmLook.strong, title: Text('Strong'),
                subtitle: Text('More of both')),
          ]),
        ),
        const _Label('Deinterlacing'),
        Choices<Deinterlace>(
          value: d.deinterlace,
          onChanged: (v) => v == null ? null : _edit((d) => d.deinterlace = v),
          child: const Column(children: [
            RadioListTile(value: Deinterlace.auto, title: Text('Automatic'),
                subtitle: Text('Removes comb lines from video the disc marks as interlaced')),
            RadioListTile(value: Deinterlace.always, title: Text('Always'),
                subtitle: Text('For a disc that still shows comb lines on motion')),
            RadioListTile(value: Deinterlace.off, title: Text('Off'),
                subtitle: Text('Show the frames exactly as they are on the disc')),
          ]),
        ),
        const _Label('Smooth motion'),
        if (Platform.isWindows)
          SwitchListTile(
            value: d.hdr,
            onChanged: (v) => _edit((d) => d.hdr = v),
            title: const Text('HDR'),
            subtitle: const Text('Shows HDR films in HDR when "Use HDR" is on in Windows\' display settings. '
                'Otherwise, and when off, their colours are converted for an ordinary screen.'),
          ),
        SwitchListTile(
          value: d.smoothMotion,
          onChanged: (v) => _edit((d) => d.smoothMotion = v),
          title: const Text('Pace the picture to the screen'),
          subtitle: const Text("Shows the disc in step with the screen's own refresh, and softens the frame changes "
              'that would otherwise judder when the two rates do not divide evenly (an NTSC DVD on a 75 Hz monitor). '
              'The screen is never switched.'),
        ),
        if (Platform.isWindows || _television)
          SwitchListTile(
            value: d.matchRefresh,
            onChanged: (v) => _edit((d) => d.matchRefresh = v),
            title: const Text("Also switch the screen's refresh rate"),
            subtitle: Text(_television
                ? 'Changes the TV to a rate that suits the disc while it plays (24 Hz for a film Blu-ray), then '
                    'back. The picture goes black for a moment at each switch.'
                : 'On screens below 100 Hz, changes to a rate that suits the disc while it plays, then '
                    'back. The screen goes black for a moment at each switch.'),
          ),
      ]),
      _Section(icon: Icons.subtitles_outlined, title: 'Subtitles', children: [
        const _Label('Text colour'),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final c in SubColor.values)
              ChoiceChip(
                selected: d.subColor == c,
                onSelected: (_) => _edit((d) => d.subColor = c),
                avatar: _Swatch(c),
                label: Text(c.label),
              ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text('Any colour other than the disc\'s gets a black outline. Disc menus always keep '
              'their own colours.', style: small),
        ),
        _SliderRow(
          label: 'Size',
          value: d.subScale,
          min: 0.5,
          max: 2.0,
          divisions: 15,
          text: '${(d.subScale * 100).round()}%',
          onChanged: (v) => _edit((d) => d.subScale = (v * 10).round() / 10),
        ),
        _SliderRow(
          label: 'Raise by',
          value: d.subRaise.toDouble(),
          min: 0,
          max: 25,
          divisions: 25,
          text: d.subRaise == 0 ? 'As on the disc' : '${d.subRaise}% of the picture',
          onChanged: (v) => _edit((d) => d.subRaise = v.round()),
        ),
        _SubPreview(color: d.subColor, scale: d.subScale, raise: d.subRaise),
        const Divider(),
        SwitchListTile(
          value: d.closedCaptions,
          onChanged: (v) => _edit((d) => d.closedCaptions = v),
          title: const Text('Show closed captions (CC)'),
          subtitle: const Text('List the captions hidden in DVD video among the subtitles'),
        ),
        if (d.closedCaptions) ...[
          const _Label('Caption style'),
          CaptionStyleEditor(style: d.captionStyle, onChanged: (s) => _edit((d) => d.captionStyle = s)),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('For closed captions only. You can also change it during a film, at the end of the '
                'subtitle list, once closed captions are on.', style: small),
          ),
        ],
      ]),
      if (_admin)
        _Section(icon: Icons.dns_outlined, title: 'Server', children: [
          ListTile(
            leading: const Icon(Icons.video_library_outlined),
            title: const Text('Libraries'),
            subtitle: Text(_libraryCount == null
                ? 'Folders of discs on the server'
                : '$_libraryCount librar${_libraryCount == 1 ? 'y' : 'ies'}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openLibraries,
          ),
          ListTile(
            leading: const Icon(Icons.manage_search),
            title: const Text('Force rescan'),
            subtitle: const Text('Read every library folder and disc again, after moving or renaming things'),
            onTap: _forceRescan,
          ),
          ListTile(
            leading: const Icon(Icons.group_outlined),
            title: const Text('Users'),
            subtitle: Text(_userCount == null ? 'Who can sign in' : '$_userCount user${_userCount == 1 ? '' : 's'}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openUsers,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('These save as soon as you change them, on the server, for everyone.', style: small),
          ),
        ]),
      if (_admin)
        _Section(icon: Icons.movie_filter_outlined, title: 'Film information', children: [
          SwitchListTile(
            value: d.autoMatch,
            onChanged: (v) => _edit((d) => d.autoMatch = v),
            title: const Text('Look up new discs automatically'),
            subtitle: const Text('Finds each film on TMDB by the disc\'s name'),
          ),
          SwitchListTile(
            value: d.discDb,
            onChanged: (v) => _edit((d) => d.discDb = v),
            title: const Text('Look up names on TheDiscDB'),
            subtitle: const Text('Names extras, episodes and tracks when you open a disc\'s page. Sends a number made from its file '
                'sizes, not its name. For a DVD it misses, use Look up in "Name tracks and extras". Names you gave stay'),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              controller: _key,
              obscureText: true,
              decoration: InputDecoration(
                labelText: 'TMDB API key',
                helperText: builtInTmdbKey.isEmpty
                    ? 'Needed to look films up (free at themoviedb.org)'
                    : 'Optional: leave empty to use the built-in key',
                border: const OutlineInputBorder(),
              ),
              onChanged: (v) => _edit((d) => d.tmdbKey = v),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              controller: _fanartKey,
              obscureText: true,
              decoration: InputDecoration(
                labelText: 'fanart.tv API key',
                helperText: builtInFanartKey.isEmpty
                    ? 'Optional: adds pictures of the discs, and more logos (free at fanart.tv)'
                    : 'Optional: leave empty to use the built-in key',
                helperMaxLines: 2,
                border: const OutlineInputBorder(),
              ),
              onChanged: (v) => _edit((d) => d.fanartKey = v),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('This product uses the TMDB API but is not endorsed or certified by TMDB.', style: small),
          ),
        ]),
      _Section(icon: Icons.info_outline, title: 'About', children: [
        ListTile(
          leading: const Icon(Icons.person_outline),
          title: Text(widget.api.account?.name ?? ''),
          subtitle: Text(_admin ? 'Signed in as an admin' : 'Signed in'),
        ),
        if (_admin)
        ListTile(
          leading: const Icon(Icons.lan_outlined),
          title: const Text('Server address'),
          subtitle: Text(widget.api.base.toString()),
        ),
        ListTile(
          leading: const Icon(Icons.favorite_outline),
          title: const Text('Credits'),
          subtitle: const Text('The people whose ideas are in BeamDisc'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CreditsScreen())),
        ),
        ListTile(
          leading: const Icon(Icons.gavel_outlined),
          title: const Text('Licenses'),
          subtitle: const Text('GNU GPL version 3 or later, and the libraries BeamDisc uses'),
          onTap: () => showLicensePage(context: context, applicationName: 'BeamDisc', applicationLegalese: legalese),
        ),
      ]),
    ];
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.icon, required this.title, required this.children});
  final IconData icon;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Row(children: [
                Icon(icon, size: 22, color: t.colorScheme.primary),
                const SizedBox(width: 10),
                Text(title, style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
              ]),
            ),
            ...children,
          ]),
        ),
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
        child: Text(text, style: Theme.of(context).textTheme.labelLarge),
      );
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.text,
    required this.onChanged,
  });
  final String label;
  final double value, min, max;
  final int divisions;
  final String text;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        child: Row(children: [
          SizedBox(width: 80, child: Text(label)),
          Expanded(
            child: Slider(value: value, min: min, max: max, divisions: divisions, onChanged: onChanged),
          ),
          SizedBox(width: 130, child: Text(text, textAlign: TextAlign.end)),
        ]),
      );
}

class _Swatch extends StatelessWidget {
  const _Swatch(this.color);
  final SubColor color;

  @override
  Widget build(BuildContext context) {
    final argb = color.argb;
    return Container(
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: argb == null ? null : Color(argb),
        gradient: argb == null
            ? const SweepGradient(colors: [Colors.white, Colors.yellow, Colors.cyan, Colors.grey, Colors.white])
            : null,
        border: Border.all(color: Colors.black54),
      ),
    );
  }
}

/// A sample line over a dark picture, roughly as the film would show it.
class _SubPreview extends StatelessWidget {
  const _SubPreview({required this.color, required this.scale, required this.raise});
  final SubColor color;
  final double scale;
  final int raise;

  @override
  Widget build(BuildContext context) {
    const h = 150.0;
    final fill = Color(color.argb ?? 0xFFE8E8E8);
    final outline = color.argb == null ? const Color(0xFF303030) : Colors.black;
    final size = 18.0 * scale;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: h,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF2B3A4A), Color(0xFF6B5A44), Color(0xFF1E2228)],
            ),
          ),
          child: Stack(children: [
            Positioned(
              left: 0,
              right: 0,
              bottom: 8 + (h - 16) * raise / 100,
              child: Text(
                'This is how subtitles will look.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: size,
                  fontWeight: FontWeight.w600,
                  color: fill,
                  shadows: [
                    for (final o in const [Offset(1.5, 0), Offset(-1.5, 0), Offset(0, 1.5), Offset(0, -1.5)])
                      Shadow(color: outline, offset: o),
                  ],
                ),
              ),
            ),
            if (color == SubColor.disc)
              const Positioned(
                left: 8,
                top: 6,
                child: Text('Colour: as the disc sets it', style: TextStyle(color: Colors.white70, fontSize: 11)),
              ),
          ]),
        ),
      ),
    );
  }
}
