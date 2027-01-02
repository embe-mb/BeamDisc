/// Runs an HD DVD's own menus: its playlist, and the applications (pages and
/// scripts) that run over its titles.
///
/// Everything on the disc is untrusted. Scripts can only reach what's here:
/// the disc's own files, a small store of their own, and the player. There is
/// no network.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' show min;
import 'dart:typed_data';
import 'dart:ui' show Offset, Size;

import 'dom.dart';
import 'engine.dart';
import 'files.dart';
import 'page.dart';
import 'playlist.dart';
import 'prelude.dart';
import 'timing.dart';
import 'xpath.dart';

/// What shows the titles. Times are in the playlist's seconds.
abstract class HdPlayer {
  /// Play title [n] from [at].
  void open(int n, double at, {required bool paused});

  /// The title has no video: show nothing.
  void blank();
  void seek(double at);
  void play();
  void pause();

  /// Where the title is, or null while that isn't known (it's opening).
  double? get position;

  /// The title ran out.
  bool get ended;
  void audio(int n);
  void subtitle(int n, bool visible);

  /// Where the film goes, on a screen of 1920x1080; [scale] is of the
  /// picture's own size.
  void layout(double x, double y, double scale, double seconds);

  /// The small video over the film, or null for none.
  void small(HdSmall? place);
  void level(String what, double v);
  void sound(Uint8List wav);
}

/// Where the small video goes, on a screen of 1920x1080. The crop is of the
/// scaled picture; [opacity] is 0 to 1.
typedef HdSmall = ({double x, double y, double scale, List<double> crop, double opacity});

/// Keeps what a disc's scripts want kept.
class HdStore {
  HdStore({Map<String, String>? kept, this.save}) : _kept = kept ?? {};
  final Map<String, String> _kept;
  final void Function(Map<String, String>)? save;
  final _files = <String, Uint8List>{};
  static const _most = 4 << 20, _mostFiles = 48 << 20;

  String? operator [](String k) => _kept[k];
  bool put(String k, String v) {
    final size = _kept.entries.fold(0, (n, e) => n + e.key.length + e.value.length);
    if (size + k.length + v.length > _most) return false;
    _kept[k] = v;
    save?.call(_kept);
    return true;
  }

  static bool _lasts(String uri) => !uri.startsWith('file:///filecache/');
  Uint8List? file(String uri) {
    final v = _files[uri];
    if (v != null) return v;
    final k = _kept['f/$uri'];
    try {
      return k == null ? null : base64Decode(k);
    } on FormatException {
      return null;
    }
  }

  bool putFile(String uri, Uint8List b) {
    if (_files.values.fold(b.length, (n, e) => n + e.length) > _mostFiles) return false;
    _files[uri] = b;
    if (_lasts(uri) && b.length < 512 << 10) put('f/$uri', base64Encode(b));
    return true;
  }

  Iterable<String> under(String uri) => {
        ..._files.keys,
        for (final k in _kept.keys)
          if (k.startsWith('f/')) k.substring(2),
      }.where((k) => k.startsWith(uri)).toList();

  bool remove(String uri) {
    final all = {uri, ...under(uri.endsWith('/') ? uri : '$uri/')};
    var any = false;
    for (final k in all) {
      any = _files.remove(k) != null || any;
      any = _kept.remove('f/$k') != null || any;
    }
    if (any) save?.call(_kept);
    return any;
  }
}

class _Timer {
  _Timer(this.length, this.clock, this.start, this.repeat);
  final double length;
  final int clock;
  double start;
  bool repeat;
}

/// One application: a page and its scripts.
class HdApp {
  HdApp(this.run, this.segment);
  final HdRuntime run;
  final HdSegment segment;
  HdPage? page;
  HdEngine? _engine;
  bool ready = false, _gone = false;
  double _start = 0, _pageStart = 0, _order = 0;
  double get order => _order;
  String _uri = '';
  Size size = const Size(1920, 1080);
  Offset at = Offset.zero;
  final Map<String, Object> variables = {};
  final _nodes = <int, HdNode>{};
  final _papers = <HdNode, HdPage>{};
  final _timers = <int, _Timer>{};
  int _next = 1, _made = 0;

  int _h(HdNode? n) {
    if (n == null) return 0;
    if (n.handle == 0) _nodes[n.handle = _next++] = n;
    return n.handle;
  }

  double _clock(int c) => c == 0 ? run.position : run._now - (c == 1 ? _start : _pageStart);

  Future<void> _load() async {
    final manifest = await run._page(segment.src);
    if (manifest == null || _gone) return;
    HdNode? first(String n) => manifest.all.where((e) => e.name == n).firstOrNull;
    final base = segment.src.substring(0, segment.src.lastIndexOf('/') + 1);
    String full(String s) => s.contains('://') ? s : '$base$s';
    final region = first('Region');
    double number(String k, double d) => double.tryParse(region?.attrs[k] ?? '') ?? d;
    size = Size(number('width', 1920).clamp(1, 4096), number('height', 1080).clamp(1, 4096));
    at = Offset(number('x', 0), number('y', 0));
    final markup = first('Markup')?.attrs['src'];
    final scripts = StringBuffer();
    for (final s in manifest.all.where((e) => e.name == 'Script').take(100)) {
      final b = await run.read(full(s.attrs['src'] ?? ''));
      if (b != null) scripts.write('${decodePage(b)}\n;\n');
    }
    final root = markup == null ? null : await run._markup(full(markup));
    if (_gone) return;
    _uri = markup == null ? '' : full(markup);
    if (scripts.isNotEmpty) {
      _engine = HdEngine(_host);
      _engine!.run(hdPrelude, file: 'player');
    }
    _start = run._now;
    _show(root);
    _js(scripts.toString(), ms: 5000);
    ready = true;
    _js('__bd.loaded(${jsonEncode(_uri)})');
    run._touched = true;
  }

  void _show(HdNode? root) {
    page = root == null ? null : HdPage(root, size: size, variables: variables);
    _pageStart = run._now;
    _feed();
  }

  /// What the player itself tells a page.
  void _feed() {
    page
      ?..setVariable('currentSubtitleTrackNumber', '${run.subtitleTrack}')
      ..setVariable('subtitleVisibility', run.subtitleVisible ? 'true' : 'false')
      ..setVariable('currentAudioTrackNumber', '${run.audioTrack}');
  }

  void _js(String code, {int ms = 2000}) {
    if (_engine == null || _gone || code.isEmpty) return;
    try {
      _engine!.run(code, file: segment.src.split('/').last, ms: ms);
    } on HdScriptError catch (e) {
      run.log('${segment.src.split('/').last}: $e');
    }
  }

  void _answer(int id, List<Object?> v) {
    if (id > 0) run._later.add(() => _js('__bd.answer($id,${jsonEncode(v)})'));
  }

  /// Tell the script. Bit 0: it stopped the event, bit 1: it wants no more
  /// done about it.
  int event(String type, Map<String, Object?> about, [HdNode? target]) {
    if (_engine == null || !ready || _gone) return 0;
    try {
      return int.tryParse(_engine!.run('__bd.event(${jsonEncode({'type': type, 'with': about, 'target': _h(target)})})')) ?? 0;
    } on HdScriptError catch (e) {
      run.log('$type: $e');
      return 0;
    }
  }

  void _end() {
    if (_gone) return;
    if (ready) _js('__bd.unload()');
    _gone = true;
    ready = false;
    _engine?.close();
    run._touched = true;
  }

  void _tick(double title) {
    final p = page;
    if (!ready || p == null && _engine == null) return;
    for (final e in [..._timers.entries]) {
      final t = e.value, now = _clock(t.clock);
      if (now < t.start) t.start = now; // the title went back
      if (now - t.start < t.length) continue;
      if (t.repeat) {
        t.start += t.length;
        if (now - t.start > t.length) t.start = now;
      } else {
        _timers.remove(e.key);
      }
      _js('__bd.fire(${e.key})');
      if (_gone) return;
    }
    if (p == null || !identical(p, page)) return;
    for (final e in p.tick(page: run._now - _pageStart, app: run._now - _start, title: title)) {
      for (final t in e.targets.isEmpty ? <HdNode?>[null] : e.targets) {
        run._later.add(() => event(e.name, e.params, t));
      }
    }
  }

  // ---- what the scripts ask for ----------------------------------------------

  Map<String, Object?> _ref(HdNode n) => {r'$node': _h(n)};
  HdPage? _paper(HdNode? root) {
    if (root == null) return null;
    if (page != null && identical(root, page!.root)) return page;
    if (_papers.length > 200) _papers.clear();
    return _papers[root] ??= HdPage(root);
  }

  HdNode _top(HdNode n) {
    while (n.parent != null) {
      n = n.parent!;
    }
    return n;
  }

  void _different(HdNode n) => page != null && identical(_top(n), page!.root) ? page!.changed() : _papers.remove(_top(n));

  String? _host(String name, String json) {
    final a = jsonDecode(json) as List;
    try {
      final r = _do(name, a);
      return r == null ? null : jsonEncode(r);
    } catch (e) {
      return jsonEncode({r'$error': '$e'});
    }
  }

  Object? _do(String name, List a) {
    HdNode? n(int i) => _nodes[a.length > i ? a[i] : 0];
    String s(int i) => a.length > i ? '${a[i]}' : '';
    int count(int i) => a.length > i && a[i] is num && (a[i] as num).isFinite ? (a[i] as num).toInt() : 0;
    final p = page;
    switch (name) {
      case 'log' || 'trace':
        run.log(s(0));
      case 'page':
        return _h(p?.root);
      case 'rootOf':
        return n(0) == null ? 0 : _h(_top(n(0)!));
      case 'byId':
        final e = _paper(n(0))?.byId(s(1));
        return _h(e);
      case 'byTag':
        final all = a.length > 2 ? n(0)?.all : n(0)?.all.skip(1);
        return [for (final e in all ?? const <HdNode>[]) if (!e.isText && (s(1) == '*' || e.name == s(1).split(':').last)) _h(e)];
      case 'name':
        return n(0)?.name;
      case 'text':
        return n(0)?.isText == true ? n(0)!.text : null;
      case 'setText':
        if (n(0) case final e? when e.isText) {
          e.text = s(1);
          _different(e);
        }
      case 'children':
        return [for (final c in n(0)?.children ?? const <HdNode>[]) _h(c)];
      case 'kin':
        final e = n(0);
        if (e == null) return 0;
        final all = e.parent?.children ?? const <HdNode>[], i = all.indexOf(e);
        return _h(switch (s(1)) {
          'parentNode' => e.parent,
          'firstChild' => e.children.firstOrNull,
          'lastChild' => e.children.lastOrNull,
          'nextSibling' => i >= 0 && i + 1 < all.length ? all[i + 1] : null,
          _ => i > 0 ? all[i - 1] : null,
        });
      case 'attr':
        return n(0)?.attrs[s(1)];
      case 'attrs':
        return n(0)?.attrs.keys.toList() ?? const [];
      case 'setAttr' || 'removeAttr':
        final e = n(0);
        if (e == null) return null;
        name == 'setAttr' ? e.attrs[s(1)] = s(2) : e.attrs.remove(s(1));
        _different(e);
      case 'create' || 'clone':
        if (++_made > 100000) throw 'too many elements';
        if (name == 'clone') return _h(n(0)?.copy(a[1] == true));
        return _h(HdNode(s(0).split(':').last, a.length > 1 ? s(1) : null));
      case 'insert':
        final to = n(0), what = n(1), before = n(2);
        if (to == null || what == null || to.within(what)) throw 'not possible';
        if (what.parent != null) {
          final was = _top(what);
          what.remove();
          _different(was);
        }
        final i = before == null ? -1 : to.children.indexOf(before);
        to.add(what, i < 0 ? null : i);
        _different(to);
      case 'remove':
        final e = n(1);
        if (e == null || !identical(e.parent, n(0))) throw 'not in it';
        final was = _top(e);
        e.remove();
        _different(was);
      case 'get':
        final e = n(0);
        return e == null ? null : _paper(_top(e))?.property(e, s(1));
      case 'set' || 'unset' || 'animate':
        final e = n(0);
        if (e == null || p == null || !e.within(p.root)) return null;
        if (name == 'set') p.setScript(e, s(1), s(2));
        if (name == 'unset') p.unset(e, s(1));
        if (name == 'animate') {
          final d = a[3];
          p.animate(e, s(1), s(2), d is num ? d.toDouble() : hdTime('$d') ?? 0, run._now - _start);
        }
      case 'xpath':
        final x = XPath.parse(s(1)), on = _paper(n(0));
        if (x == null || on == null) return null;
        final v = x.eval(on, n(2));
        if (v is! List) return v is double && !v.isFinite ? null : v;
        return [
          for (final e in v)
            e is XAttr ? {'name': e.name, 'nodeName': e.name, 'value': e.value, 'nodeValue': e.value} : _ref(e as HdNode),
        ];
      case 'getVar':
        final v = variables[s(0)];
        return v == null ? '' : xString(v);
      case 'setVar':
        p == null ? variables[s(0)] = s(1) : p.setVariable(s(0), s(1));
      case 'load':
        unawaited(_turn(s(0)));
      case 'again':
        run._later.add(() => _js('__bd.loaded(${jsonEncode(_uri)})'));
      case 'dispatch':
        final about = Map<String, Object?>.from(a[1] as Map)..remove('type');
        run._later.add(() => run.tell(s(0), about));
      case 'timer':
        if (a[1] != true) {
          _timers.remove(count(0));
        } else {
          final t = a[3], c = count(4);
          final l = hdTime('$t') ?? 0;
          if (_timers.length < 500) _timers[count(0)] = _Timer(l, c, _clock(c), a[2] == true);
        }
      case 'timerRepeat':
        _timers[count(0)]?.repeat = a[1] == true;
      case 'keepGet':
        final v = run.store['${s(0)}/${s(1)}'];
        _answer(count(2), [v == null ? -2 : 1, s(1), v ?? '']);
      case 'keepSet':
        _answer(count(3), [run.store.put('${s(0)}/${s(1)}', s(2)) ? 1 : -4, s(1), s(2)]);
      case 'file':
        unawaited(_file(s(0), run._local(s(1)), count(2), a.length > 3 ? s(3) : ''));
      case 'xml':
        unawaited(() async {
          final root = await run._page(s(0));
          _answer(count(1), [root == null ? 0 : 1, _h(root)]);
        }());
      case 'xmlText':
        final root = parsePage(s(0));
        if (root == null) throw 'not XML';
        return _h(root);
      case 'xmlWrite':
        final e = n(0), u = run._local(s(1));
        final ok = e != null && !u.startsWith(HdFiles.root) && run.store.putFile(u, utf8.encode(_xml(e)));
        _answer(count(2), [ok ? 1 : 0]);
      default:
        return run._ask(name, a);
    }
    return null;
  }

  Future<void> _turn(String uri) async {
    final root = await run._markup(uri.contains('://') ? uri : '${_uri.substring(0, _uri.lastIndexOf('/') + 1)}$uri');
    if (_gone || root == null) return;
    _js('__bd.unload();__bd.reset()');
    _uri = uri;
    _show(root);
    _js('__bd.loaded(${jsonEncode(uri)})');
  }

  Future<void> _file(String what, String uri, int id, String to) async {
    const ok = 1, missing = -2, refused = -5, full = -4;
    final store = run.store, disc = uri.startsWith(HdFiles.root);
    if (what == 'info') {
      final size = store.file(uri)?.length ?? await run.files.size(uri);
      final dir = size == null && store.under(uri.endsWith('/') ? uri : '$uri/').isNotEmpty;
      return _answer(id, size == null && !dir ? [null, missing] : [
        {r'$file': {'uri': uri, 'size': size ?? 0, 'readOnly': disc}}, ok //
      ]);
    }
    if (what == 'list') {
      return _answer(id, [
        [
          for (final f in store.under(uri)) {r'$file': {'uri': f, 'size': store.file(f)?.length ?? 0}}
        ],
        ok
      ]);
    }
    if (what == 'open' || what == 'new') {
      final b = what == 'new' ? Uint8List(0) : await run.read(uri);
      return _answer(id, b == null ? [null, missing] : [
        {r'$text': decodePage(b), 'uri': uri}, ok //
      ]);
    }
    if (what == 'mkdir') return _answer(id, [ok]);
    if (what == 'copy' || what == 'move') {
      final b = await run.read(uri), t = run._local(to);
      if (b == null) return _answer(id, [missing]);
      if (t.startsWith(HdFiles.root) || disc && what == 'move') return _answer(id, [refused]);
      final done = store.putFile(t, b);
      if (done && what == 'move') store.remove(uri);
      return _answer(id, [done ? ok : full]);
    }
    if (disc) return _answer(id, [refused]);
    if (what == 'remove') return _answer(id, [store.remove(uri) ? ok : missing]);
    _answer(id, [store.putFile(uri, utf8.encode(to)) ? ok : full]);
  }
}

String _xml(HdNode n) {
  String q(String s) => const HtmlEscape(HtmlEscapeMode.attribute).convert(s).replaceAll('&#47;', '/');
  if (n.isText) return q(n.text ?? '');
  final a = n.attrs.entries.map((e) => ' ${e.key}="${q(e.value)}"').join();
  return n.children.isEmpty ? '<${n.name}$a/>' : '<${n.name}$a>${n.children.map(_xml).join()}</${n.name}>';
}

class HdRuntime {
  HdRuntime({required this.files, required this.playlist, required this.player, required this.store, this.menuLanguage = 'en', this.audioLanguage = '', void Function(String)? log})
      : _log = log;

  final HdFiles files;
  HdPlaylist playlist;
  final HdPlayer player;
  final HdStore store;
  final String menuLanguage, audioLanguage;
  final void Function(String)? _log;

  /// Nothing more to play.
  void Function()? onEnd;

  /// Something on the screen is different.
  void Function()? onChange;

  /// Every application running, back to front.
  final List<HdApp> apps = [];
  final Map<HdSegment, HdApp> _running = {};
  final _later = <void Function()>[];
  final Map<String, String> _params = {};
  final Map<String, double> _levels = {'main.alpha': 255, 'sub.alpha': 255};

  /// The small video's place, once this title's program gave it one.
  List<double>? _small;
  bool _smallTold = false;

  /// Show it there. One that is only told how opaque to be stays hidden, but
  /// is there by the time it's wanted.
  void _showSmall() {
    _smallTold = true;
    final l = _small, a = _levels['sub.alpha']!;
    player.small((
      x: l?[0] ?? 0, y: l?[1] ?? 0, scale: l?[2] ?? 1,
      crop: l != null && l.length > 6 ? l.sublist(3, 7) : const [0, 0, 0, 0],
      // Some count to 255, some to 1.
      opacity: l == null ? 0 : a > 1 ? min(a / 255, 1) : a > 0 ? 1 : 0,
    ));
  }
  double _now = 0, _own = 0, _last = -1, _layoutEnd = 0;
  bool _touched = false, _busy = false, _still = false, _done = false, _opening = false;
  int _logged = 0, _run = 0;
  HdTitle? title;
  bool playing = false;
  int _chapter = -1;
  int audioTrack = 1, subtitleTrack = 0;
  bool subtitleVisible = false;
  String _content = '', _provider = '';

  /// Where the title is.
  double position = 0;

  void log(String s) {
    if (_logged++ < 2000) _log?.call(s.length > 600 ? s.substring(0, 600) : s);
  }

  Future<Uint8List?> read(String uri) async {
    final u = _local(uri);
    return store.file(u) ?? await files.read(u);
  }

  String _local(String u) => u.trim().replaceAll('\\', '/').toLowerCase();
  Future<HdNode?> _page(String uri) async {
    final b = await read(uri);
    return b == null ? null : parsePage(decodePage(b));
  }

  /// A page with everything it includes.
  Future<HdNode?> _markup(String uri) async {
    final root = await _page(uri);
    if (root == null) return null;
    root.attrs.putIfAbsent('xml:base', () => uri.substring(0, uri.lastIndexOf('/') + 1));
    var left = 300;
    Future<void> into(HdNode at, int deep) async {
      for (final n in root.all.where((n) => n.name == 'include' && n.within(at)).toList()) {
        if (left-- <= 0 || deep > 5) return;
        final u = HdPage.resolve(n, n.attrs['href'] ?? '');
        final got = await _page(u);
        final p = n.parent!, i = p.children.indexOf(n);
        n.remove();
        if (got == null) continue;
        final base = u.substring(0, u.lastIndexOf('/') + 1);
        final parts = got.name != 'root' ? [(p, got)] : [
          for (final h in [...got.children])
            for (final c in [...h.children])
              (h.name == p.name ? p : root.children.where((r) => r.name == h.name).firstOrNull ?? p, c),
        ];
        var k = i;
        for (final (to, c) in parts) {
          if (!c.isText) c.attrs.putIfAbsent('xml:base', () => got.attrs['xml:base'] ?? base);
          to.add(c, identical(to, p) ? k++ : null);
          await into(c, deep + 1);
        }
      }
    }

    await into(root, 0);
    return root;
  }

  Future<void> start() async {
    final id = await files.read('${HdFiles.root}discid.dat');
    if (id != null && id.length >= 60) {
      String guid(int at) {
        final h = [for (final b in id.sublist(at, at + 16)) b.toRadixString(16).padLeft(2, '0')].join().toUpperCase();
        return [h.substring(0, 8), h.substring(8, 12), h.substring(12, 16), h.substring(16, 20), h.substring(20)].join('-');
      }

      _provider = guid(28);
      _content = guid(44);
    }
    await _begin();
  }

  Future<void> _begin() async {
    final p = playlist, first = p.first ?? p.titles.first;
    await Future.wait([for (final s in _wanted(p.applications, 0)) _launch(s)]);
    if (_done || !identical(p, playlist)) return;
    _go(first, 0, false);
  }

  /// Those meant to run at [t], in the language that suits.
  Iterable<HdSegment> _wanted(List<HdSegment> all, double t) {
    final now = all.where((s) => s.autorun && s.begin <= t + 0.001 && t < s.end).toList();
    final has = now.map((s) => s.language).where((l) => l.isNotEmpty).toSet();
    final l = has.contains(menuLanguage) ? menuLanguage : has.contains(playlist.language) ? playlist.language : has.firstOrNull;
    return now.where((s) => s.language.isEmpty || s.language == l);
  }

  Future<void> _launch(HdSegment s) async {
    if (_running.containsKey(s)) return;
    final a = _running[s] = HdApp(this, s);
    a._order = s.order + _run++ / 1e6;
    apps
      ..add(a)
      ..sort((x, y) => x._order.compareTo(y._order));
    try {
      await a._load();
    } catch (e) {
      log('${s.src}: $e');
    }
  }

  void _stop(HdSegment s) {
    final a = _running.remove(s);
    if (a == null) return;
    apps.remove(a);
    a._end();
  }

  /// Start a title at [at].
  Future<void> _go(HdTitle t, double at, bool paused) async {
    final was = title;
    if (was != null) tell('title_end', {'id': was.id, 'number': was.number});
    if (_done) return;
    title = t;
    position = _own = at;
    _last = at - 0.001;
    _chapter = -1;
    _opening = true;
    final run = ++_opened;
    if (!identical(was, t)) {
      _small = null;
      _levels['sub.alpha'] = 255;
      if (_smallTold) player.small(null);
      _smallTold = false;
      final keep = {...playlist.applications};
      for (final s in [..._running.keys]) {
        if (!keep.contains(s)) _stop(s);
      }
    }
    // An application meant for the title's start is there when it starts.
    final wait = Future.wait([for (final s in _wanted(t.segments, at)) _launch(s)]);
    await wait.timeout(const Duration(seconds: 15), onTimeout: () => const []);
    if (_done || run != _opened) return;
    playing = !paused;
    _still = false;
    if (t.hasVideo) {
      player.open(t.number, at, paused: paused);
    } else {
      player.blank();
    }
    _opening = false;
    if (audioTrack > t.audio.length) audioTrack = 1;
    tell('title_begin', {'id': t.id, 'number': t.number});
    _state();
  }

  int _opened = 0;

  void _state() => tell('play_state', {'newValue': playing ? 1 : 2, 'oldValue': playing ? 2 : 1});

  /// Tell every application.
  int tell(String type, Map<String, Object?> about) {
    if (!type.startsWith('controller_')) log('$type $about at ${hdTimeText(position)}');
    var r = 0;
    for (final a in apps.reversed.toList()) {
      final v = a.event(type, about);
      r |= v;
      if (v & 1 != 0 && type.startsWith('controller_')) break;
    }
    return r;
  }

  void play() {
    if (playing) return;
    playing = true;
    if (title?.hasVideo == true) player.play();
    _state();
  }

  void pause() {
    if (!playing) return;
    playing = false;
    if (title?.hasVideo == true) player.pause();
    _state();
  }

  void jump(HdTitle t, double at, {bool paused = false}) {
    log('jump to ${t.id} ${hdTimeText(at)}');
    at = at.clamp(0, t.seconds > 0 ? t.seconds : double.infinity);
    if (!identical(t, title) || _opening) {
      unawaited(_go(t, at, paused));
      return;
    }
    position = _own = at;
    _last = at - 0.001;
    if (t.hasVideo) player.seek(at);
    paused ? pause() : play();
    _touched = true;
  }

  /// The viewer goes somewhere else in this title. A disc player says it plays
  /// again after that, and discs go by it to show what belongs there.
  void seek(double at) {
    final t = title;
    if (t == null || _opening) return;
    jump(t, at, paused: !playing);
    if (playing) _state();
  }

  /// Called for every picture of the screen. [now] only goes forward.
  void tick(double now) {
    if (_done || _busy) return;
    _busy = true;
    try {
      final by = (now + _ahead - _now).clamp(0.0, 0.25);
      _now += by;
      final t = title;
      if (t != null && !_opening) {
        if (t.hasVideo) {
          position = player.position ?? position;
        } else if (playing) {
          position = _own = _own + by;
        }
        _along(t);
      }
      for (final a in [...apps]) {
        a._tick(position);
      }
      _flush();
      if (_layoutEnd > 0 && _now >= _layoutEnd) _layoutEnd = 0;
      if (_pressed != null && !_held && _now >= _until) _release();
      _lookOn();
      final sum = apps.fold(apps.length, (n, a) => n + (a.page?.revision ?? 0) * 31 + identityHashCode(a.page));
      if (_touched || sum != _seen) {
        _seen = sum;
        _touched = false;
        onChange?.call();
      }
    } finally {
      _busy = false;
    }
  }

  int _seen = 0;
  double _ahead = 0; // how far skipping moved the discs' clocks on

  void _flush() {
    for (var i = 0; i < 200 && _later.isNotEmpty; i++) {
      final all = [..._later];
      _later.clear();
      for (final f in all) {
        if (_done) return;
        f();
      }
    }
  }

  /// What happens as a title goes on.
  void _along(HdTitle t) {
    final from = _last, to = position;
    if (to < from - 0.05) {
      _last = to - 0.001; // it went back
    } else if (to > from) {
      _last = to;
      // Also those the viewer jumped past: one of them can be what brings up
      // the menu.
      for (final (id, at) in t.events) {
        if (at > from && at <= to) tell('scheduled_event', {'id': id});
      }
      if (to - from < 3) {
        if (playing) {
          for (final at in t.pauses) {
            if (at > from && at <= to) {
              pause();
              break;
            }
          }
        }
      }
    }
    if (!identical(t, title) || _opening) return;
    for (final s in t.segments) {
      final on = _running.containsKey(s);
      if (on && (to < s.begin - 0.05 || to >= s.end)) _stop(s);
    }
    for (final s in _wanted(t.segments, to)) {
      if (!_running.containsKey(s)) unawaited(_launch(s));
    }
    final c = t.chapterAt(to);
    if (c != _chapter) {
      final old = _chapter;
      _chapter = c;
      if (old >= 0) tell('chapter', {'newValue': c, 'oldValue': old});
    }
    final over = t.hasVideo ? player.ended || t.seconds > 0 && to >= t.seconds - 0.01 : t.seconds > 0 && to >= t.seconds;
    if (over && playing && !_still && identical(t, title)) {
      _still = true;
      // What plays first is followed by the first title, unless it says.
      final next = playlist.byId(t.onEnd) ?? (identical(t, playlist.first) ? playlist.titles.first : null);
      if (next != null) {
        unawaited(_go(next, 0, false));
      } else {
        tell('title_end', {'id': t.id, 'number': t.number});
        playing = false;
        onEnd?.call();
      }
    }
  }

  Object? _ask(String name, List a) {
    String s(int i) => a.length > i ? '${a[i]}' : '';
    double d(int i) => a.length > i && a[i] is num ? (a[i] as num).toDouble() : 0;
    HdTitle? at(Object? n) => playlist.titles.where((t) => t.number == n).firstOrNull ?? (n == 0 ? playlist.first : null);
    switch (name) {
      case 'player':
        return switch (s(0)) {
          'playState' => title == null ? 0 : playing ? 1 : 2,
          'elapsedTime' => hdTimeText(position),
          'title' => title?.number,
          'chapter' => title?.chapterAt(position) ?? 0,
          'titleCount' => playlist.titles.length,
          'currentAudioTrackNumber' || 'selectedAudioTrackNumber' => audioTrack,
          'currentSubtitleTrackNumber' || 'selectedSubtitleTrackNumber' => subtitleTrack,
          'selectedAudioLanguageCode' => title?.audio.where((t) => t.number == audioTrack).firstOrNull?.language ?? audioLanguage,
          'selectedSubtitleLanguageCode' => title?.subtitles.where((t) => t.number == subtitleTrack).firstOrNull?.language ?? '',
          'subtitleVisible' => subtitleVisible,
          'menuLanguage' => menuLanguage,
          'contentId' => _content,
          'providerId' => _provider,
          'main.changing' => _layoutEnd > _now,
          'main.width' => 1920,
          'main.height' => 1080,
          final k => _levels[k] ?? (k.contains('.') ? 0 : null),
        };
      case 'titleNumber':
        final t = playlist.byId(s(0)) ?? at(int.tryParse(s(0)));
        return t?.number;
      case 'title':
        final t = at(a[0]);
        return {...?t?.node.attrs, 'id': t?.id, 'chapterCount': t?.chapters.length ?? 0};
      case 'chapterTime':
        final c = at(a[0])?.chapters ?? const [], i = d(1).toInt();
        return hdTimeText(i >= 0 && i < c.length ? c[i] : 0);
      case 'jump':
        final t = at(a[0]), i = d(1).toInt();
        if (t == null) throw 'no such title';
        final base = i >= 0 && i < t.chapters.length ? t.chapters[i] : 0.0;
        _later.add(() => jump(t, base + (hdTime(s(2)) ?? 0), paused: a.length > 3 && a[3] == true));
      case 'play':
        _later.add(play);
      case 'pause':
        _later.add(pause);
      case 'stop':
        _later.add(() => onEnd?.call());
      case 'playlist':
        unawaited(_replace(s(0)));
      case 'audio':
        final n = d(0).toInt();
        if (n < 1 || n == audioTrack) return null;
        final old = audioTrack;
        audioTrack = n;
        player.audio(n);
        _heard('audio_track', old, n);
      case 'audioLanguage':
        final t = title?.audio.where((t) => t.language == s(0)).firstOrNull;
        if (t != null) return _ask('audio', [t.number]);
      case 'subtitleLanguage':
        final t = title?.subtitles.where((t) => t.language == s(0)).firstOrNull;
        if (t != null) return _ask('subtitle', [t.number]);
      case 'subtitle' || 'subtitleVisible':
        final old = subtitleTrack;
        name == 'subtitle' ? subtitleTrack = d(0).toInt() : subtitleVisible = a[0] == true;
        player.subtitle(subtitleTrack, subtitleVisible);
        _heard('subtitle_track', old, subtitleTrack);
      case 'level':
        _levels[s(0)] = d(1);
        s(0) == 'sub.alpha' ? _showSmall() : player.level(s(0), d(1));
      case 'layout':
        final l = (a[1] as List).map((v) => v is num ? v.toDouble() : hdTime('$v') ?? 0.0).toList();
        if (l.length < 3) return null;
        final time = l.length > 7 ? l[7] : 0.0;
        if (s(0) == 'sub') {
          _small = l;
          _showSmall();
        } else {
          _layoutEnd = _now + time;
          player.layout(l[0], l[1], l[2], time);
        }
      case 'sound':
        unawaited(() async {
          final b = await read(s(0));
          if (b != null && !_done) player.sound(b);
        }());
      case 'param':
        return _params[s(0)];
      case 'setParam':
        if (_params.length < 5000) _params[s(0)] = s(1);
      default:
        log('not known: $name');
    }
    return null;
  }

  void _heard(String type, int old, int now) {
    for (final a in apps) {
      a._feed();
    }
    if (old != now) _later.add(() => tell(type, {'newValue': now, 'oldValue': old}));
  }

  /// The viewer chose a track in the player's own controls.
  void chose({int? audio, int? subtitle, bool? visible}) {
    final a = audioTrack, s = subtitleTrack;
    audioTrack = audio ?? a;
    subtitleTrack = subtitle ?? s;
    subtitleVisible = visible ?? subtitleVisible;
    _heard('audio_track', a, audioTrack);
    _heard('subtitle_track', s, subtitleTrack);
  }

  /// Another playlist of the disc's takes over.
  Future<void> _replace(String uri) async {
    final b = await read(uri);
    final p = b == null ? null : HdPlaylist.parse(decodePage(b));
    if (p == null) return log('no playlist $uri');
    if (_done) return;
    _opened++;
    for (final s in [..._running.keys]) {
      _stop(s);
    }
    _later.clear();
    title = null;
    playlist = p;
    await _begin();
  }

  // ---- the viewer --------------------------------------------------------------

  static const up = 0x26, down = 0x28, left = 0x25, right = 0x27, enter = 0x0d, keyPlay = 0xfa, keyPause = 0xb3;
  static const skipNext = 0xc7, skipBack = 0xc8, menu = 0xce, topMenu = 0xcf, back = 0xd0, resume = 0xd1;
  static const _ways = {0x26: 'Up', 0x28: 'Down', 0x25: 'Left', 0x27: 'Right', 0x29: 'LeftUp', 0x2a: 'RightUp', 0x2b: 'LeftDown', 0x2c: 'RightDown'};

  HdApp? _pressed;
  bool _held = false;
  double _until = 0;

  /// The application the viewer is in: the front one with something to choose.
  HdApp? get _front {
    for (final a in apps.reversed) {
      final p = a.page;
      if (a.ready && p?.focused != null && p!.canSelect(p.focused!)) return a;
    }
    for (final a in apps.reversed) {
      if (a.ready && a.page != null && a.page!.boxes((_) => null).any((b) => b.shown && !b.rect.isEmpty && a.page!.canSelect(b.node))) return a;
    }
    return null;
  }

  /// Whether there's a menu to choose from on the screen.
  bool get choosing => _front != null;

  /// Whether a menu is on the screen: something to choose, and pictures or
  /// words of the page it's on. (Some pages keep a hidden button selected all
  /// through the film.)
  bool menuShown(Size? Function(String) natural) {
    final f = _front;
    if (f == null) return false;
    return f.page!.boxes(natural).any((b) {
      if (!b.shown || b.opacity < 0.05 || b.hole || b.image == null && b.text == null && b.color == null) return false;
      final on = b.rect.intersect(Offset.zero & f.size);
      return on.width > 16 && on.height > 16;
    });
  }

  /// Past what plays before the menu: to where the disc brings something up,
  /// or to what follows this title.
  bool skip() {
    final t = title;
    if (t == null || _opening) return false;
    // A disc can also wait for its menu by the clock.
    final waits = [
      for (final a in apps)
        for (final w in a._timers.values)
          if (w.clock != 0 && !w.repeat && w.start + w.length - a._clock(w.clock) > 1.5) w.start + w.length - a._clock(w.clock),
    ]..sort();
    if (waits.isNotEmpty && position + waits.first < t.seconds) {
      final by = waits.first;
      _ahead += by;
      _now += by;
      jump(t, position + by);
      return true;
    }
    final marks = t.events.map((e) => e.$2).where((at) => at > position + 0.5).toList()..sort();
    final next = playlist.byId(t.onEnd) ?? (identical(t, playlist.first) ? playlist.titles.first : null);
    if (marks.isNotEmpty) {
      jump(t, marks.first - 0.05);
    } else if (next != null && !identical(next, t)) {
      jump(next, 0);
    } else {
      return false;
    }
    return true;
  }

  /// The viewer pauses or goes on.
  void toggle() => key(playing ? keyPause : keyPlay);

  /// A key by the disc's number for it. Whether anything was done.
  bool key(int k, {bool pressed = true, bool holding = false}) {
    if (_done) return false;
    if (!pressed) {
      _held = false;
      tell('controller_key_up', {'key': k});
      return true;
    }
    if (tell('controller_key_down', {'key': k}) & 2 != 0) return true;
    _look = null; // the user knows where to go
    final f = _front, way = _ways[k];
    if (way != null) return f != null && f.page!.navigate(way);
    if (k == enter) {
      if (f?.page?.focused case final n? when f!.page!.canSelect(n)) {
        _press(f, n, holding);
        return true;
      }
      return false;
    }
    switch (k) {
      case keyPlay:
        play();
      case keyPause:
        playing ? pause() : play();
      case skipNext || skipBack:
        final t = title;
        if (t == null || t.chapters.isEmpty) return false;
        final c = t.chapterAt(position) + (k == skipNext ? 1 : position - t.chapters[t.chapterAt(position)] > 3 ? 0 : -1);
        if (c >= t.chapters.length) return false;
        jump(t, t.chapters[c < 0 ? 0 : c]);
      default:
        return false;
    }
    return true;
  }

  void _press(HdApp a, HdNode n, bool holding) {
    a.page!.setActioned(n);
    _pressed = a;
    _held = holding;
    _until = _now + 0.05;
  }

  void _release() {
    _pressed?.page?.setActioned(null);
    _pressed = null;
  }

  (HdApp, HdNode)? _under(Offset p, Size? Function(String) natural) {
    for (final a in apps.reversed) {
      final n = a.ready ? a.page?.at(p - a.at, natural) : null;
      if (n != null) return (a, n);
    }
    return null;
  }

  // ---- buttons that are only dots --------------------------------------------

  final _stands = Expando<HdNode>(); // the button a picture stands for
  final _looked = Expando<bool>();
  _Look? _look;

  /// The button whose picture is at [p], on a page whose real buttons are
  /// dots. Which picture lights up for which button is only the script's
  /// knowledge, so the first time every button gets its turn.
  (HdApp, HdNode)? _pictured(Offset p, Size? Function(String) natural, bool press) {
    if (_look case final l?) {
      l.at = p;
      l.press |= press;
      return null;
    }
    for (final a in apps.reversed) {
      final page = a.ready ? a.page : null, on = page?.focused;
      if (on == null || !page!.canSelect(on) || !page.isDot(on)) continue;
      final all = page.pictures(natural);
      final b = all.where((b) => b.rect.contains(p - a.at)).lastOrNull;
      if (b == null) continue;
      final n = _stands[b.node];
      if (n != null && page.canSelect(n)) return (a, n);
      if (_looked[b.node] == true) continue;
      final buttons = page.around(on);
      if (buttons.length < 2) continue;
      _look = _Look(a, page, on, buttons, [for (final b in all) b.node], natural, p, press);
      return null;
    }
    return null;
  }

  void _lookOn() {
    final l = _look;
    if (l == null) return;
    if (!identical(l.app.page, l.page) || !apps.contains(l.app)) {
      _look = null;
      return;
    }
    if (_now < l.until) return;
    if (l.i >= 0) l.frames.add([for (final n in l.pictures) l.page.value(n, 'style:backgroundFrame')]);
    if (++l.i < l.buttons.length) {
      l.page.setFocus(l.buttons[l.i]);
      l.until = _now + 0.12;
      return;
    }
    _look = null;
    for (var k = 0; k < l.pictures.length; k++) {
      _looked[l.pictures[k]] = true;
      final v = [for (final f in l.frames) f[k]];
      // The odd one out; of two, the later picture.
      final odd = [for (var i = 0; i < v.length; i++) if (v.where((x) => x == v[i]).length == 1) i];
      if (odd.isEmpty) continue;
      if (v.length == 2) {
        _stands[l.pictures[k]] = l.buttons[(int.tryParse(v[1]) ?? 0) > (int.tryParse(v[0]) ?? 0) ? 1 : 0];
      } else if (odd.length == 1) {
        _stands[l.pictures[k]] = l.buttons[odd.single];
      }
    }
    l.page.setFocus(l.was);
    point(l.at, l.natural, press: l.press);
  }

  /// The pointer is at [p] on a 1920x1080 screen. Whether it's on a button.
  bool point(Offset p, Size? Function(String) natural, {bool press = false}) {
    final hit = _under(p, natural) ?? _pictured(p, natural, press);
    for (final a in apps) {
      a.page?.setPointed(identical(a, hit?.$1) ? hit!.$2 : null);
    }
    if (hit == null) return press && _look?.press == true;
    hit.$1.page!.setFocus(hit.$2);
    if (press) _press(hit.$1, hit.$2, false);
    return true;
  }

  void close() {
    _done = true;
    for (final a in apps) {
      a._end();
    }
    apps.clear();
    _running.clear();
  }
}

/// Finding out which picture goes with which button.
class _Look {
  _Look(this.app, this.page, this.was, this.buttons, this.pictures, this.natural, this.at, this.press);
  final HdApp app;
  final HdPage page;
  final HdNode was;
  final List<HdNode> buttons, pictures;
  final Size? Function(String) natural;
  final frames = <List<String>>[];
  Offset at;
  bool press;
  int i = -1;
  double until = 0;
}
