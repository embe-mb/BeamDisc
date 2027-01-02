/// The objects a disc's scripts find in the player, in the script's own
/// language. Everything they do goes through one function of the app's.
library;

const hdPrelude = r'''
(function (G) {
  var raw = G.__host; delete G.__host;
  function host(name) {
    var r = raw(name, JSON.stringify(Array.prototype.slice.call(arguments, 1)));
    if (r === null || r === undefined || r === '') return undefined;
    r = JSON.parse(r);
    if (r && r.$error) { var e = new Error(r.$error); e.number = r.number || 0; throw e; }
    return r;
  }
  function log(e) { try { raw('log', JSON.stringify([String(e && e.message || e) + (e && e.stack ? '\n' + e.stack : '')])); } catch (x) {} }
  function call(f, self, args) { try { return f.apply(self, args); } catch (e) { log(e); } }
  function str(v) { return v === undefined || v === null ? '' : String(v); }
  function define(o, name, get, set) { Object.defineProperty(o, name, { get: get, set: set || function () {}, enumerable: true, configurable: true }); }

  // ---- calls that answer later
  var waiting = {}, nextWait = 1;
  function later(f) { if (typeof f !== 'function') return 0; waiting[nextWait] = f; return nextWait++; }
  function revive(v) {
    if (v && typeof v === 'object') {
      if (v.$node) return node(v.$node);
      if (v.$file) return fileInfo(v.$file);
      if (v.$text !== undefined) return textStream(v);
      if (v instanceof Array) return list(v.map(revive));
    }
    return v;
  }

  // ---- elements
  var nodes = {};
  function props(h, space) {
    var own = {
      getProperty: function (n) { var v = host('get', h, space + n); return v === undefined ? '' : v; },
      setProperty: function (n, v) { host('set', h, space + n, str(v)); },
      unsetProperty: function (n) { host('unset', h, space + n); },
      animateProperty: function (n, v, d) { host('animate', h, space + n, str(v), typeof d === 'number' ? d : str(d)); },
      item: function () { return null; }
    };
    return new Proxy(own, {
      get: function (t, n) { return typeof n !== 'string' || n in t ? t[n] : t.getProperty(n); },
      set: function (t, n, v) { t.setProperty(n, v); return true; }
    });
  }
  function list(a) {
    a.item = function (i) { return a[i] === undefined ? null : a[i]; };
    return a;
  }
  function attribute(h, n) {
    var v = host('attr', h, n);
    if (v === undefined) return null;
    var a = { name: n, nodeName: n };
    define(a, 'value', function () { return str(host('attr', h, n)); }, function (x) { host('setAttr', h, n, str(x)); });
    define(a, 'nodeValue', function () { return a.value; }, function (x) { a.value = x; });
    return a;
  }
  var kin = ['parentNode', 'firstChild', 'lastChild', 'nextSibling', 'previousSibling'];
  function Node(h) {
    this.$h = h;
    this.style = props(h, 'style:');
    this.state = props(h, 'state:');
    this.core = new Proxy({}, {
      get: function (t, n) { return typeof n === 'string' ? str(host('attr', h, n === 'className' ? 'class' : n)) : undefined; },
      set: function (t, n, v) { host('setAttr', h, String(n), str(v)); return true; }
    });
    this.attributes = {
      getNamedItem: function (n) { return attribute(h, n); },
      setNamedItem: function (a) { host('setAttr', h, a.name, str(a.value)); return a; },
      removeNamedItem: function (n) { host('removeAttr', h, n); }
    };
    define(this.attributes, 'length', function () { return host('attrs', h).length; });
    this.attributes.item = function (i) { var n = host('attrs', h)[i]; return n === undefined ? null : attribute(h, n); };
  }
  var N = Node.prototype;
  kin.forEach(function (k) { define(N, k, function () { return node(host('kin', this.$h, k)); }); });
  define(N, 'childNodes', function () { return list(host('children', this.$h).map(node)); });
  define(N, 'nodeName', function () { return host('name', this.$h); });
  define(N, 'tagName', function () { return host('name', this.$h); });
  define(N, 'nodeType', function () { return host('name', this.$h) === '#text' ? 3 : 1; });
  define(N, 'ownerDocument', function () { return documentOf(this.$h); });
  define(N, 'id', function () { return str(host('attr', this.$h, 'id')); }, function (v) { host('setAttr', this.$h, 'id', str(v)); });
  ['data', 'nodeValue'].forEach(function (k) {
    define(N, k, function () { var v = host('text', this.$h); return v === undefined ? null : v; }, function (v) { host('setText', this.$h, str(v)); });
  });
  N.getAttribute = function (n) { return str(host('attr', this.$h, n)); };
  N.setAttribute = function (n, v) { host('setAttr', this.$h, n, str(v)); };
  N.removeAttribute = function (n) { host('removeAttr', this.$h, n); };
  N.hasAttribute = function (n) { return host('attr', this.$h, n) !== undefined; };
  N.getAttributeNode = function (n) { return attribute(this.$h, n); };
  N.hasChildNodes = function () { return host('children', this.$h).length > 0; };
  N.appendChild = function (c) { host('insert', this.$h, c.$h, 0); return c; };
  N.insertBefore = function (c, b) { host('insert', this.$h, c.$h, b ? b.$h : 0); return c; };
  N.removeChild = function (c) { host('remove', this.$h, c.$h); return c; };
  N.replaceChild = function (c, b) { host('insert', this.$h, c.$h, b.$h); host('remove', this.$h, b.$h); return b; };
  N.cloneNode = function (deep) { return node(host('clone', this.$h, !!deep)); };
  N.getElementsByTagName = function (n) { return list(host('byTag', this.$h, n).map(node)); };
  N.focus = function () { host('set', this.$h, 'state:focused', 'true'); };
  function node(h) { return h ? nodes[h] || (nodes[h] = new Node(h)) : null; }

  var docs = {};
  function documentOf(h) { var r = host('rootOf', h); return r === host('page') ? G.document : other(r); }
  function common(d, root) {
    define(d, 'documentElement', function () { return node(root()); });
    d.createElement = function (n) { return node(host('create', n)); };
    d.createTextNode = function (t) { return node(host('create', '#text', str(t))); };
    d.getElementsByTagName = function (n) { return list(host('byTag', root(), n, true).map(node)); };
    d.evaluateXPath = function (x, from) {
      var r = host('xpath', root(), str(x), from ? from.$h : 0);
      return revive(r);
    };
    d.getElementById = function (id) { return node(host('byId', root(), str(id))); };
    define(d, 'firstChild', function () { return node(root()); });
    define(d, 'lastChild', function () { return node(root()); });
    define(d, 'childNodes', function () { var n = node(root()); return list(n ? [n] : []); });
    d.hasChildNodes = function () { return !!root(); };
    d.nodeName = '#document'; d.nodeType = 9;
    return d;
  }
  // A document the script read itself.
  function other(h) {
    return h ? docs[h] || (docs[h] = common({ $h: h, load: function () {} }, function () { return h; })) : null;
  }
  var page = common({
    getXPathVariable: function (n) { return str(host('getVar', str(n))); },
    setXPathVariable: function (n, v) { host('setVar', str(n), str(v)); },
    load: function (u) { host('load', str(u)); }
  }, function () { return host('page'); });
  G.document = new Proxy(page, {
    get: function (t, n) { return typeof n !== 'string' || n in t ? t[n] : t.getElementById(n) || undefined; }
  });

  // ---- events
  var hears = {}, stop = false, prevent = false;
  function Event(type) { this.type = type; this.bubbles = this.cancelable = true; }
  Event.prototype.initEvent = function (type, b, c) { this.type = str(type); this.bubbles = !!b; this.cancelable = !!c; };
  Event.prototype.stopPropagation = function () { stop = true; };
  Event.prototype.preventDefault = function () { prevent = true; };
  Event.prototype.isDefaultPrevented = function () { return prevent; };
  var app = {
    addEventListener: function (type, f, capture) {
      if (typeof f !== 'function' && !(f && f.handleEvent)) return;
      var l = hears[type] || (hears[type] = []);
      if (!l.some(function (x) { return x.f === f && x.c === !!capture; })) l.push({ f: f, c: !!capture });
    },
    removeEventListener: function (type, f, capture) {
      if (hears[type]) hears[type] = hears[type].filter(function (x) { return x.f !== f || x.c !== !!capture; });
    },
    link: function (uri) { host('load', str(uri)); },
    createEvent: function (type) { return new Event(str(type)); },
    dispatchEvent: function (e) {
      var o = {};
      for (var k in e) if (Object.prototype.hasOwnProperty.call(e, k) && typeof e[k] !== 'function' && typeof e[k] !== 'object') o[k] = e[k];
      host('dispatch', str(e.type), o);
      return true;
    },
    createTimer: function (time, clock, f) {
      var id = later(f), on = false, repeat = true;
      var t = { clock: clock, time: time };
      function tell() { host('timer', id, on, repeat, str(t.time), t.clock); }
      define(t, 'enabled', function () { return on; }, function (v) { on = !!v; tell(); });
      define(t, 'autoReset', function () { return repeat; }, function (v) { repeat = !!v; host('timerRepeat', id, repeat); });
      timers[id] = function () { if (!repeat) on = false; call(f, t, [t]); };
      return t;
    },
    setMarkupLoadedHandler: function (f) { loaded = f; if (isLoaded && typeof f === 'function') { isLoaded = false; host('again'); } },
    setUnloadHandler: function (f) { unloaded = f; },
    setInterval: undefined
  };
  define(app, 'markupLoadedHandler', function () { return loaded; }, function (f) { app.setMarkupLoadedHandler(f); });
  define(app, 'unloadedHandler', function () { return unloaded; }, function (f) { unloaded = f; });
  define(app, 'document', function () { return G.document; });
  app.CLOCK_TITLE = 0; app.CLOCK_APPLICATION = 1; app.CLOCK_PAGE = 2;
  var timers = {}, loaded = null, unloaded = null, isLoaded = false;
  G.application = app;
  for (var k in app) if (typeof app[k] === 'function') G[k] = app[k];

  G.__bd = {
    event: function (e) {
      var o = new Event(e.type);
      for (var k in e.with) o[k] = e.with[k];
      if (e.target) o.target = o.currentTarget = node(e.target);
      stop = prevent = false;
      (hears[e.type] || []).slice().forEach(function (l) { l.f.handleEvent ? call(l.f.handleEvent, l.f, [o]) : call(l.f, app, [o]); });
      return (stop ? 1 : 0) + (prevent ? 2 : 0);
    },
    fire: function (id) { if (timers[id]) timers[id](); },
    answer: function (id, a) { var f = waiting[id]; delete waiting[id]; if (f) call(f, G, a.map(revive)); },
    loaded: function (uri) { isLoaded = true; if (typeof loaded === 'function') call(loaded, app, [uri]); },
    unload: function () { if (typeof unloaded === 'function') call(unloaded, app, []); },
    reset: function () { nodes = {}; docs = {}; }
  };
  Object.freeze(G.__bd);
  Object.defineProperty(G, '__bd', { writable: false, configurable: false });

  // ---- the player
  function getter(o, name, key) { define(o, name, function () { return revive(host('player', key || name)); }); }
  var stateConstants = { PLAYSTATE_STOP: 0, PLAYSTATE_PLAY: 1, PLAYSTATE_PAUSE: 2, PLAYSTATE_FAST_FORWARD: 3, PLAYSTATE_FAST_REVERSE: 4, PLAYSTATE_FAST_FWD: 3, PLAYSTATE_FAST_REV: 4, PLAYSTATE_SLOW_FWD: 5, PLAYSTATE_SLOW_REV: 6, PLAYSTATE_SLOW_FORWARD: 5, PLAYSTATE_SLOW_REVERSE: 6 };
  function chapter(t, i) {
    return {
      number: i,
      get titleTimeBegin() { return host('chapterTime', t, i); },
      jump: function (time, still) { host('jump', t, i, str(time), !!still); }
    };
  }
  function title(n) {
    if (n === undefined || n === null) return null;
    var a = host('title', n);
    var t = {
      attributes: a, id: a.id, number: n,
      jump: function (time, still) { host('jump', n, -1, str(time), !!still); },
      chapters: new Proxy([], {
        get: function (x, i) {
          if (i === 'length') return a.chapterCount;
          if (i === 'item') return function (k) { return chapter(n, +k); };
          return typeof i === 'string' && /^\d+$/.test(i) && +i < a.chapterCount ? chapter(n, +i) : x[i];
        }
      })
    };
    define(t, 'elapsedTime', function () { return host('player', 'elapsedTime'); });
    define(t, 'currentChapter', function () { return chapter(n, host('player', 'chapter')); });
    return t;
  }
  var pl = {
    play: function (speed) { host('play'); }, pause: function () { host('pause'); }, stop: function () { host('stop'); },
    fastForward: function () { host('play'); }, load: function (u) { host('playlist', str(u)); },
    titles: new Proxy([], {
      get: function (x, i) {
        if (i === 'length') return host('player', 'titleCount');
        if (i === 'item') return function (k) { return title(host('titleNumber', k)); };
        return typeof i === 'string' && !(i in x) ? title(host('titleNumber', i)) || undefined : x[i];
      }
    })
  };
  for (var s in stateConstants) pl[s] = stateConstants[s];
  getter(pl, 'playState');
  define(pl, 'currentTitle', function () { return title(host('player', 'title')); });
  define(pl, 'currentChapter', function () { return chapter(host('player', 'title'), host('player', 'chapter')); });
  function layer(name) {
    var v = { changeLayout: function () { host('layout', name, Array.prototype.map.call(arguments, function (a) { return a && a.n !== undefined ? a.n / a.d : a; })); } };
    define(v, 'alpha', function () { return host('player', name + '.alpha'); }, function (x) { host('level', name + '.alpha', +x); });
    ['x', 'y', 'width', 'height', 'changing'].forEach(function (k) { getter(v, k, name + '.' + k); });
    return v;
  }
  function sound(name) {
    return {
      setVolumes: function (a) { host('level', name + '.volume', +a); },
      setMixing: function (a) { host('level', name + '.volume', +a); },
      play: function (u) { host('sound', str(u)); }, stop: function () {}
    };
  }
  var tracks = {
    selectAudioTrackNumber: function (n) { host('audio', +n); },
    selectSubtitleTrackNumber: function (n) { host('subtitle', +n); },
    selectAudioLanguage: function (l) { host('audioLanguage', str(l)); },
    selectSubtitleLanguage: function (l) { host('subtitleLanguage', str(l)); }
  };
  ['currentAudioTrackNumber', 'currentSubtitleTrackNumber', 'selectedAudioTrackNumber', 'selectedSubtitleTrackNumber',
    'selectedAudioLanguageCode', 'selectedSubtitleLanguageCode'].forEach(function (k) { getter(tracks, k); });
  var subtitle = {};
  define(subtitle, 'visible', function () { return host('player', 'subtitleVisible'); }, function (v) { host('subtitleVisible', !!v); });
  var network = { throughput: 0, HTTP_GET: 0, HTTP_POST: 1 };
  define(network, 'connected', function () { return false; });
  G.Player = {
    playlist: pl, track: tracks, subtitle: subtitle,
    video: { main: layer('main'), sub: layer('sub') },
    audio: { main: sound('main'), sub: sound('sub'), effect: sound('effect') },
    createVideoScale: function (n, d) { return { n: +n, d: +d || 1, numerator: +n, denominator: +d || 1 }; },
    generalParameters: {
      availableNumber: 1000,
      getValue: function (n) { var v = host('param', str(n)); return v === undefined ? '' : v; },
      setValue: function (n, v) { host('setParam', str(n), str(v)); }
    },
    capabilities: { network: network, persistentStorage: {}, display: { width: 1920, height: 1080 } },
    resetHardware: function () {}
  };
  define(G.Player, 'menuLanguage', function () { return host('player', 'menuLanguage'); });

  // ---- keeping things, files, XML
  function info(o, kind) {
    o['get' + kind + 'Information'] = kind === 'Content'
      ? function (id, k, f) { host('keepGet', 'c/' + id, str(k), later(f)); }
      : function (k, f) { host('keepGet', 'p', str(k), later(f)); };
    o['set' + kind + 'Information'] = kind === 'Content'
      ? function (id, k, v, f) { host('keepSet', 'c/' + id, str(k), str(v), later(f)); }
      : function (k, v, f) { host('keepSet', 'p', str(k), str(v), later(f)); };
  }
  var device = { name: 'required', freeSpace: 64 << 20, totalSpace: 128 << 20, uri: 'file:///required/' };
  info(device, 'Content'); info(device, 'Provider');
  G.PersistentStorageManager = {
    STORAGE_REQUIRED: 1, STORAGE_ADDITIONAL: 2, STORAGE_ALL: 3, SUCCEEDED: 1, FAILED: 0, ARGUMENT: -1, FILE_NOT_FOUND: -2,
    getPersistentStorageDevices: function (k) { return list(k === 2 ? [] : [device]); }
  };
  define(G.PersistentStorageManager, 'contentId', function () { return host('player', 'contentId'); });
  define(G.PersistentStorageManager, 'providerId', function () { return host('player', 'providerId'); });

  function fileInfo(f) { f.readOnly = !!f.readOnly; return f; }
  function textStream(t) {
    var at = 0, s = str(t.$text);
    return {
      uri: t.uri, readAll: function () { var r = s.slice(at); at = s.length; return r; },
      readLine: function () { var e = s.indexOf('\n', at), r = e < 0 ? s.slice(at) : s.slice(at, e); at = e < 0 ? s.length : e + 1; return r; },
      get atEndOfStream() { return at >= s.length; },
      write: function (x) { s += str(x); }, writeLine: function (x) { s += str(x) + '\n'; },
      close: function () {}, get $s() { return s; }
    };
  }
  G.FileIO = {
    SUCCEEDED: 1, FAILED: 0, IO: -1, FILE_NOT_FOUND: -2, DIRECTORY_NOT_FOUND: -3, NOT_ENOUGH_SPACE: -4, NOT_PERMITTED: -5, ARGUMENT: -6,
    FILE_IOMODE_READ: 1, FILE_IOMODE_WRITE: 2, FILE_IOMODE_READWRITE: 3,
    getFileInfo: function (u, f) { host('file', 'info', str(u), later(f)); },
    getDirectoryInfo: function (u, f) { host('file', 'info', str(u), later(f)); },
    getFiles: function (u, f) { host('file', 'list', str(u), later(f)); },
    createDirectory: function (u, f) { host('file', 'mkdir', str(u), later(f)); },
    remove: function (u, r, f) { host('file', 'remove', str(u), later(f)); },
    copy: function (a, b, o, f) { host('file', 'copy', str(a), later(f), str(b)); },
    move: function (a, b, f) { host('file', 'move', str(a), later(f), str(b)); },
    openTextFile: function (u, m, c, x, f) { host('file', m === 1 ? 'open' : 'new', str(u), later(f)); },
    saveTextFile: function (t, f) { host('file', 'save', str(t.uri), later(f), t.$s); }
  };
  G.XMLParser = {
    READY: 1, BUSY: 2, OK: 1, FAILED: 0, UTF8: 0, UTF16: 1,
    status: function () { return 1; },
    parse: function (u, f) { host('xml', str(u), later(f && function (st, h) { f(st, other(h)); })); },
    parseString: function (s) { return other(host('xmlText', str(s))); },
    write: function (d, u, e, f) { host('xmlWrite', d.$h || (d.documentElement && d.documentElement.$h), str(u), later(f)); }
  };
  G.Diagnostics = {
    TRACE_LEVEL_INFO: 3, TRACE_LEVEL_ERROR: 1, listeners: { add: function () {}, remove: function () {} },
    trace: { writeLine: function (s) { host('trace', str(s)); }, write: function (s) { host('trace', str(s)); }, flush: function () {} }
  };
  G.Network = {
    HTTP_GET: 0, HTTP_POST: 1,
    createHTTPClient: function () { var e = new Error('the network is not available'); e.number = -1; throw e; }
  };
  // ---- keys
  var keys = {PLAY: 250, PAUSE: 179, FF: 193, FR: 194, SF: 195, SR: 196, STEP_NEXT: 197, STEP_PREV: 198, SKIP_NEXT: 199, SKIP_PREV: 200, SUBTITLE_SWITCH: 201, SUBTITLE: 202, CC: 203, ANGLE: 204, AUDIO: 205, MENU: 206, TOP_MENU: 207, BACK: 208, RESUME: 209, LEFT: 37, UP: 38, RIGHT: 39, DOWN: 40, LEFTUP: 41, UPLEFT: 41, RIGHTUP: 42, UPRIGHT: 42, LEFTDOWN: 43, DOWNLEFT: 43, RIGHTDOWN: 44, DOWNRIGHT: 44, TAB: 9, A_BUTTON: 112, B_BUTTON: 113, C_BUTTON: 114, D_BUTTON: 115, E_BUTTON: 116, F_BUTTON: 117, ENTER: 13, ESC: 27, MOUSE_1: 1, MOUSE_2: 2, MOUSE_3: 4, MOUSE_4: 5, MOUSE_5: 6};
  for (var i = 0; i < 10; i++) keys[i] = 48 + i;
  for (var n in keys) G['VK_' + n] = keys[n];
  G.console = undefined;
})(this);
''';
