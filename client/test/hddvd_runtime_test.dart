import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:beamdisc/hddvd/engine.dart';
import 'package:beamdisc/hddvd/files.dart';
import 'package:beamdisc/hddvd/playlist.dart';
import 'package:beamdisc/hddvd/runtime.dart';
import 'package:flutter_test/flutter_test.dart';

class FakePlayer implements HdPlayer {
  final did = <String>[];
  double? at;
  bool over = false;
  @override
  void open(int n, double at, {required bool paused}) {
    this.at = at;
    over = false;
    did.add('open $n $at');
  }

  @override
  void blank() => did.add('blank');
  @override
  void seek(double at) {
    this.at = at;
    did.add('seek $at');
  }

  @override
  void play() => did.add('play');
  @override
  void pause() => did.add('pause');
  @override
  double? get position => at;
  @override
  bool get ended => over;
  @override
  void audio(int n) => did.add('audio $n');
  @override
  void subtitle(int n, bool visible) => did.add('subtitle $n $visible');
  @override
  void layout(double x, double y, double scale, double seconds) => did.add('layout main');
  @override
  void small(HdSmall? place) => did.add('small ${place == null ? 'off' : '${place.x} ${place.y} ${place.scale.toStringAsFixed(2)} ${place.crop} ${place.opacity}'}');
  @override
  void level(String what, double v) => did.add('level $what $v');
  @override
  void sound(Uint8List wav) => did.add('sound');
}

/// An archive as on a disc.
Uint8List archive(Map<String, String> files) {
  final head = BytesBuilder(), body = BytesBuilder();
  final start = 32 + files.keys.fold<int>(0, (n, k) => n + 46 + k.length);
  files.forEach((k, v) {
    final b = utf8.encode(v);
    final e = ByteData(14)
      ..setUint32(0, start + body.length)
      ..setUint32(4, b.length)
      ..setUint8(13, k.length);
    head
      ..add(e.buffer.asUint8List())
      ..add(latin1.encode(k))
      ..add(Uint8List(32));
    body.add(b);
  });
  final top = Uint8List(32)..setAll(0, latin1.encode('HDDVDACA'));
  ByteData.sublistView(top).setUint16(12, files.length);
  return (BytesBuilder()..add(top)..add(head.takeBytes())..add(body.takeBytes())).takeBytes();
}

const list = '''<?xml version="1.0"?><Playlist><TitleSet timeBase="60fps" defaultLanguage="en">
<FirstPlayTitle titleDuration="00:00:02:00"><PrimaryAudioVideoClip src="A.MAP" titleTimeBegin="00:00:00:00" titleTimeEnd="00:00:02:00"/></FirstPlayTitle>
<Title id="menu" titleNumber="1" titleDuration="00:00:10:00" onEnd="menu"><PrimaryAudioVideoClip src="A.MAP" titleTimeBegin="00:00:00:00" titleTimeEnd="00:00:10:00"/>
<ScheduledControlList><Event id="mark" titleTime="00:00:05:00"/><PauseAt titleTime="00:00:06:00"/></ScheduledControlList>
<ApplicationSegment src="file:///dvddisc/ADV_OBJ/m.aca/menu.xmf" titleTimeBegin="00:00:00:00" titleTimeEnd="00:00:10:00" zOrder="1"/></Title>
<Title id="film" titleNumber="2" titleDuration="00:01:00:00"><PrimaryAudioVideoClip src="B.MAP" titleTimeBegin="00:00:00:00" titleTimeEnd="00:01:00:00"/>
<ChapterList><Chapter titleTimeBegin="00:00:00:00"/><Chapter titleTimeBegin="00:00:30:00"/></ChapterList>
<TrackNavigationList><AudioTrack track="1" langcode="en:01"/><AudioTrack track="2" langcode="fr:01"/></TrackNavigationList></Title>
<PlaylistApplication src="file:///dvddisc/ADV_OBJ/all.xmf" zOrder="0"/></TitleSet></Playlist>''';

const page = '''<root xmlns="x" xmlns:style="http://a#style" xmlns:state="http://a#state"><head><include href="look.xss"/>
<timing clock="page"><par><cue begin="//button[state:actioned()=true()]" dur="1f"><event name="pressed"><param name="how" value="hard"/></event></cue></par></timing></head>
<body><button id="one" style="big" style:x="100px" style:y="100px" state:focused="true"/><button id="two" style="big" style:x="400px" style:y="100px"/></body></root>''';

void main() {
  final dll = File('../build/win/prefix/bin/beamdisc_hdi.dll');
  final skip = HdEngine.available ? null : 'no script engine here (set BEAMDISC_HDI to ${dll.absolute.path})';

  Future<(HdRuntime, FakePlayer, List<String>, void Function(double))> start(String script, {String all = '', HdStore? store, String markup = page}) async {
    final got = <String, Uint8List>{
      'm.aca': archive({
        'menu.xmf': '<Application><Region x="0" y="0" width="1920" height="1080"/><Script src="a.js"/><Script src="b.js"/><Markup src="menu.xmu"/></Application>',
        'a.js': 'var before = "a";',
        'b.js': script,
        'menu.xmu': markup,
        'look.xss': '<styling xmlns:style="http://a#style"><style id="big" style:position="absolute" style:width="200px" style:height="50px"/></styling>',
      }),
      'all.xmf': utf8.encode('<Application><Script src="all.js"/></Application>'),
      'all.js': utf8.encode(all),
    };
    final names = got.keys.toList();
    final files = HdFiles((i, from, n) async => Uint8List.sublistView(got[names[i]]!, from, from + n),
        [for (final n in names) (name: n.toUpperCase(), size: got[n]!.length)]);
    final p = FakePlayer(), said = <String>[];
    final r = HdRuntime(files: files, playlist: HdPlaylist.parse(list)!, player: p, store: store ?? HdStore(), log: (s) {
      // What the scripts say, not the player's own notes.
      if (!RegExp(r'^(title_\w+|play_state|scheduled_event|chapter|\w+_track|hello) \{|^jump to').hasMatch(s)) said.add(s);
    });
    addTearDown(r.close);
    var now = 0.0;
    void go(double s) {
      for (var i = 0; i < s * 60; i++) {
        now += 1 / 60;
        if (p.at != null && r.playing) p.at = p.at! + 1 / 60;
        r.tick(now);
      }
    }

    await r.start();
    await pumpEventQueue();
    return (r, p, said, go);
  }

  test('an archive', () async {
    final a = archive({for (var i = 0; i < 2000; i++) 'file$i.txt': 'text $i'});
    final f = HdFiles((i, from, n) async => Uint8List.sublistView(a, from, from + n), [(name: 'X.ACA', size: a.length)]);
    expect(utf8.decode((await f.read('file:///dvddisc/ADV_OBJ/x.aca/File1999.txt'))!), 'text 1999');
    expect(await f.read('file:///dvddisc/ADV_OBJ/x.aca/none'), null);
    expect(await f.read('file:///etc/passwd'), null);
    expect(await f.size('file:///dvddisc/ADV_OBJ/x.aca'), a.length);
  });

  test('titles, events, keys and buttons', () async {
    final (r, p, said, go) = await start('''
      addEventListener("pressed", function (e) { Diagnostics.trace.writeLine("pressed " + e.target.core.id + " " + e.how + " " + before); Player.playlist.titles["film"].chapters[1].jump("00:00:01:00", false); }, false);
      addEventListener("scheduled_event", function (e) { Diagnostics.trace.writeLine("at " + e.id + " " + Player.playlist.currentTitle.elapsedTime); }, false);
      addEventListener("controller_key_down", function (e) { if (e.key == VK_MENU) { e.preventDefault(); Diagnostics.trace.writeLine("menu"); } }, false);
      setMarkupLoadedHandler(function () { var e = createEvent("hello"); e.initEvent("hello", true, true); e.from = document.one.core.id; dispatchEvent(e); });
    ''', all: 'addEventListener("hello", function (e) { Diagnostics.trace.writeLine("hello from " + e.from); }, false);');
    expect(p.did, ['open 0 0.0']);
    go(2.1);
    await pumpEventQueue();
    expect(p.did.last, 'open 1 0.0');
    go(0.1);
    expect(said.where((s) => s == 'hello from one'), hasLength(1));
    go(6);
    expect(said.last, startsWith('at mark 00:00:05:0'));
    expect(p.did.last, 'pause'); // the disc says to wait there
    expect(r.playing, false);
    expect(r.key(HdRuntime.menu), true);
    expect(said.last, 'menu');
    expect(r.apps.last.page!.focused!.id, 'one');
    expect(r.key(HdRuntime.right), true);
    expect(r.apps.last.page!.focused!.id, 'two');
    expect(r.key(HdRuntime.right), false);
    expect(r.point(const Offset(150, 120), (_) => null), true);
    expect(r.point(const Offset(950, 820), (_) => null), false);
    r.key(HdRuntime.enter);
    go(0.2);
    await pumpEventQueue();
    expect(said.last, 'pressed one hard a');
    expect(p.did.last, 'open 2 31.0');
    expect(r.apps.length, 1); // the menu went with its title
    expect(r.key(HdRuntime.skipBack), true);
    expect(p.did.last, 'seek 0.0');
  }, skip: skip);

  test('timers, storage, documents', () async {
    final kept = <String, String>{};
    final (r, _, said, go) = await start('''
      function say(s) { Diagnostics.trace.writeLine("" + s); }
      var n = 0, t = createTimer("00:00:01:00", 1, function () { say("tick " + ++n); if (n == 2) t.enabled = false; });
      t.enabled = true;
      var d = PersistentStorageManager.getPersistentStorageDevices(1)[0];
      d.setContentInformation("me", "k", "v1", function (r) { d.getContentInformation("me", "k", function (r, k, v) { say(r + k + v); }); });
      var x = XMLParser.parseString("<a><b n='1'/><b n='2'>two</b></a>");
      say(x.evaluateXPath("/a/b[@n='2']").item(0).firstChild.data + x.getElementsByTagName("b").length);
      var c = x.createElement("c"); c.setAttribute("q", "<&>"); x.documentElement.insertBefore(c, x.documentElement.firstChild);
      XMLParser.write(x, "file:///required/x.xml", XMLParser.UTF16, function (s) { XMLParser.parse("file:///required/x.xml", function (s, y) { say(s + y.documentElement.firstChild.getAttribute("q")); say("whole " + y.childNodes.length + y.childNodes.item(0).nodeName + y.lastChild.nodeName + y.hasChildNodes()); }); });
      FileIO.getFileInfo("file:///required/none", function (f, e) { say(e == FileIO.FILE_NOT_FOUND); });
      document.one.style.animateProperty("opacity", "0;1", 1);
      document.setXPathVariable("v", 3); say(document.getXPathVariable("v") + document.two.style.width);
      try { Network.createHTTPClient(); } catch (e) { say("no network"); }
      say(typeof fetch + typeof std + typeof __host);
    ''', store: HdStore(kept: kept));
    go(2.1);
    await pumpEventQueue();
    for (var i = 0; i < 30; i++) {
      go(0.1);
      await pumpEventQueue();
    }
    expect(said.toSet(), containsAll(['two2', '3200px', 'no network', 'undefinedundefinedundefined', '1kv1', '1<&>', 'whole 1aatrue', 'true', 'tick 1', 'tick 2']));
    expect(said, isNot(contains('tick 3')));
    expect(kept['c/me/k'], 'v1');
    expect(r.apps.last.page!.value(r.apps.last.page!.byId('one')!, 'style:opacity'), '1');
  }, skip: skip);

  test('the small video', () async {
    final (r, p, _, go) = await start('''
      var v = Player.video.sub;
      v.alpha = 0;
      addEventListener("scheduled_event", function (e) { v.changeLayout(1350, 690, Player.createVideoScale(2, 3), 0, 0, 446, 342, "00:00:00:00"); v.alpha = 255; v.alpha = 51; }, false);
      addEventListener("pressed", function () { Player.playlist.titles["film"].jump("00:00:00:00", false); }, false);
      addEventListener("play_state", function () { if (Player.playlist.currentTitle.elapsedTime < "00:00:02:00") v.alpha = 0; }, false);
    ''');
    List<String> small() => p.did.where((s) => s.startsWith('small')).toList();
    expect(small(), isEmpty);
    go(2.1);
    await pumpEventQueue();
    // Not to be seen, but there by the time it is.
    expect(small().toSet(), ['small 0.0 0.0 1.00 [0.0, 0.0, 0.0, 0.0] 0.0']);
    go(5.5);
    const at = 'small 1350.0 690.0 0.67 [0.0, 0.0, 446.0, 342.0]';
    expect(small().skip(small().length - 3), ['$at 0.0', '$at 1.0', '$at 0.2']);
    // The viewer goes back: the disc is told, and hides it again.
    r.play();
    p.did.clear();
    r.seek(1);
    expect(p.did.first, 'seek 1.0');
    expect(small().last, '$at 0.0');
    r.key(HdRuntime.enter);
    go(0.2);
    await pumpEventQueue();
    expect(r.title!.id, 'film');
    expect(small().last, 'small off');
  }, skip: skip);

  test('scripts that never end or fail', () async {
    final (r, p, said, go) = await start('setMarkupLoadedHandler(function () { while (true) {} }); addEventListener("scheduled_event", function () { none.x = 1; }, false);');
    go(2.1);
    await pumpEventQueue();
    go(5.5);
    expect(said.any((s) => s.contains('none')), true);
    expect(r.title!.id, 'menu');
    expect(p.did.last, 'open 1 0.0');
  }, skip: skip);

  test('the mouse finds buttons that are only dots with pictures elsewhere', () async {
    String dot(String id, String left, String right, [String more = '']) =>
        '<button id="$id" style="dot" style:navLeft="$left" style:navRight="$right" $more/>';
    String pic(String id, int x) => '<div id="$id" style:position="absolute" style:x="${x}px" style:y="500px" style:width="200px" '
        'style:height="60px" style:backgroundImage="url(\'a.png\') url(\'b.png\')"/>';
    final markup = '''<root xmlns="x" xmlns:style="http://a#style" xmlns:state="http://a#state"><head>
<styling><style id="dot" style:position="absolute" style:x="10px" style:y="10px" style:width="10px" style:height="10px"/></styling>
<timing clock="page"><par>
<cue begin="//button[state:focused()=true() and @id!=\$lit]" dur="1f"><event name="lit"/></cue>
<cue begin="//button[state:actioned()=true()]" dur="1f"><event name="pressed"/></cue></par></timing></head>
<body>${dot('b1', 'b3', 'b2', 'state:focused="true"')}${dot('b2', 'b1', 'b3')}${dot('b3', 'b2', 'b1')}
${pic('p2', 700)}${pic('p1', 100)}${pic('p3', 1300)}</body></root>''';
    final (r, _, said, go) = await start('''
application.addEventListener("lit", function (e) {
  var id = e.target.core.id;
  document.setXPathVariable("lit", id);
  for (var i = 1; i < 4; i++) document.getElementById("p" + i).style.setProperty("backgroundFrame", id == "b" + i ? "1" : "0");
}, false);
application.addEventListener("pressed", function (e) { Diagnostics.trace.writeLine("pressed " + e.target.core.id); }, false);
''', markup: markup);
    go(2.5);
    await pumpEventQueue();
    go(0.5);
    final page = r.apps.last.page!;
    expect(page.focused!.id, 'b1');
    expect(r.point(const Offset(800, 530), (_) => null), false); // the first time, it has to find out
    go(1);
    expect(page.focused!.id, 'b2');
    expect(r.point(const Offset(1400, 530), (_) => null), true);
    expect(page.focused!.id, 'b3');
    expect(r.point(const Offset(500, 530), (_) => null), false); // between two pictures
    expect(page.focused!.id, 'b3');
    expect(r.point(const Offset(150, 530), (_) => null, press: true), true);
    go(0.3);
    expect(said.last, 'pressed b1');
  }, skip: skip);
}
