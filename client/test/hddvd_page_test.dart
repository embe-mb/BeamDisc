import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:beamdisc/hddvd/dom.dart';
import 'package:beamdisc/hddvd/page.dart';
import 'package:beamdisc/hddvd/timing.dart';
import 'package:beamdisc/hddvd/xpath.dart';
import 'package:flutter_test/flutter_test.dart';

HdPage page(String timing, String body, {String styling = '', String clock = 'page'}) => HdPage(parsePage('''
<?xml version="1.0"?>
<root xmlns="http://www.dvdforum.org/2005/ihd" xmlns:s="http://www.dvdforum.org/2005/ihd#style" xmlns:state="http://www.dvdforum.org/2005/ihd#state">
<head><styling>$styling</styling><timing clock="$clock">$timing</timing></head><body xml:base="file:///dvddisc/ADV_OBJ/a.aca/">$body</body></root>''')!);

List<String> run(HdPage p, double t) => [for (final e in p.tick(page: t, app: t, title: t)) '${e.name}:${e.targets.map((n) => n.id).join(',')}'];

void main() {
  test('reads pages, whatever they call their namespaces', () {
    final p = page('', '<div id="a" s:x="5px"><!-- > --><p>1 &lt; 2 &#65;</p></div>');
    expect(p.byId('a')!.attrs['style:x'], '5px');
    expect(p.byId('a')!.words, '1 < 2 A');
    expect(parsePage('<a><b></a>'), isNull);
    expect(parsePage('<a>' * 100 + '</a>' * 100), isNull);
    expect(parsePage(''), isNull);
    final u16 = Uint8List.fromList([0xff, 0xfe, for (final c in '<a b="é"/>'.codeUnits) ...[c & 255, c >> 8]]);
    expect(parsePage(decodePage(u16))!.attrs['b'], 'é');
    expect(parsePage(decodePage(utf8.encode('\ufeff<a b="é"/>')))!.attrs['b'], 'é');
  });

  test('expressions', () {
    final p = page('', '<button id="b1" class="x y"/><button id="b2" class="y" s:opacity="0.5"/>')
      ..variables.addAll({'m': 'on', 'n': '', 'k': 3.0});
    Object x(String s) => XPath.parse(s)!.eval(p);
    p.setFocus(p.byId('b2'));
    expect(xBool(x(r"($m='on' and not(boolean($n))) or false()")), isTrue);
    expect(x(r'$k = 3'), isTrue);
    expect((x("//button[state:focused()=true()]") as List).single, p.byId('b2'));
    expect((x("id('b2')[state:focused()=1]") as List), hasLength(1));
    expect((x("id('b1')[state:focused()=0]") as List), hasLength(1));
    expect(x("count(class('y'))"), 2.0);
    expect(x("style:opacity(id('b2'))='0.5'"), isTrue);
    expect(x("count(//button[@id='b1'])"), 1.0);
    expect(x("id('b2')[not(state:actioned())]"), hasLength(1));
    expect(x("//body/button[2]/@id"), hasLength(1));
    expect(x('2 + 3 * 2 = 8'), isTrue);
    expect(x("concat('a', substring('hello', 2, 3))"), 'aell');
    expect(XPath.parse('id('), isNull);
    expect(XPath.parse('nosuch()'), isNull);
    expect(XPath.parse('(' * 500), isNull);
  });

  test('a cue begins again only after its condition was false', () {
    final p = page(r'''<par><cue begin="$go='1'" dur="100ms"><event name="e"/></cue></par>''', '<div id="d"/>');
    expect(run(p, 0), isEmpty);
    p.setVariable('go', '1');
    expect(run(p, 0.1), hasLength(1));
    expect(run(p, 0.3), isEmpty);
    expect(run(p, 0.5), isEmpty);
    p.setVariable('go', '0');
    run(p, 0.6);
    p.setVariable('go', '1');
    expect(run(p, 0.7), hasLength(1));
  });

  test("a cue's event comes from the elements that began it", () {
    final p = page('<par><cue begin="//button[state:actioned()=true()]" dur="1ms"><event name="go"/></cue></par>',
        '<button id="a"/><button id="b"/>');
    run(p, 0);
    p.setActioned(p.byId('b'));
    expect(run(p, 0.02), ['go:b']);
    expect(run(p, 0.04), isEmpty);
    p.setActioned(null);
    run(p, 0.06);
    p.setActioned(p.byId('a'));
    expect(run(p, 0.08), ['go:a']);
  });

  test('animation, holding, and the end of what it is in', () {
    final p = page(r'''<par><par begin="$on='1'" end="$on='0'">
      <cue select="id('d')" dur="1s" fill="hold"><set s:display="auto"/><animate s:y="0px;10px;30px"/></cue></par></par>''',
        '<div id="d" s:display="none" s:y="5px"/>');
    final d = p.byId('d')!;
    run(p, 0);
    expect(p.value(d, 'style:display'), 'none');
    p.setVariable('on', '1');
    run(p, 1);
    run(p, 1.25);
    expect(p.value(d, 'style:y'), '5px');
    run(p, 1.75);
    expect(p.value(d, 'style:y'), '20px');
    run(p, 5);
    expect(p.value(d, 'style:y'), '30px');
    expect(p.value(d, 'style:display'), 'auto');
    p.setVariable('on', '0');
    run(p, 5.1);
    expect(p.value(d, 'style:y'), '5px');
    expect(p.value(d, 'style:display'), 'none');
  });

  test('a seq runs in order and adding adds', () {
    final p = page('''<seq><cue select="id('d')" dur="1s"><animate additive="sum" s:y="0px;-10px"/></cue>
      <cue select="id('d')" begin="1s" dur="1s"><set s:y="1px"/></cue></seq>''', '<div id="d" s:y="100px"/>');
    final d = p.byId('d')!;
    String y(double t) {
      run(p, t);
      return p.value(d, 'style:y');
    }

    expect([y(0), y(0.5), y(1.5), y(2.5), y(3.5)], ['100px', '95px', '100px', '1px', '100px']);
  });

  test('the title clock can go back, and starts in the middle', () {
    final p = page('''<par><cue select="id('d')" begin="00:00:10:00" dur="5s"><set s:display="auto"/><event name="s"/></cue></par>''',
        '<div id="d" s:display="none"/>', clock: 'title');
    final d = p.byId('d')!;
    bool shown(double t) {
      run(p, t);
      return p.value(d, 'style:display') == 'auto';
    }

    expect([shown(0), shown(12), shown(14.9), shown(16), shown(11), shown(60), shown(3)], [false, true, true, false, true, false, false]);
    expect(run(page('''<par><cue begin="1s" dur="1s"><event name="old"/></cue></par>''', '', clock: 'title'), 50), isEmpty);
  });

  test('who has the last word', () {
    final p = page(r'''<par><cue select="id('d')"><set s:x="3px"/></cue></par>''', '<div id="d" style="q"><p id="k" s:opacity="inherit"/></div>',
        styling: '<style id="base" s:x="1px" s:color="red"/><style id="q" style="base" s:opacity="0.5"/>');
    final d = p.byId('d')!, k = p.byId('k')!;
    expect(p.value(d, 'style:x'), '1px');
    run(p, 0);
    expect(p.value(d, 'style:x'), '3px');
    p.setScript(d, 'style:x', '4px');
    expect(p.value(d, 'style:x'), '4px');
    p.unset(d, 'style:x');
    expect(p.value(d, 'style:x'), '3px');
    expect(p.value(k, 'style:color'), 'red');
    expect(p.value(k, 'style:opacity'), '0.5');
    // Not faded twice.
    expect(p.boxes((_) => null).last.opacity, 0.5);
    p.animate(d, 'style:x', '10px;20px', 1, 0);
    run(p, 0.5);
    expect(p.value(d, 'style:x'), '15px');
    run(p, 2);
    expect(p.value(d, 'style:x'), '20px');
  });

  test('places boxes and finds buttons', () {
    final p = page('', '''<div s:position="absolute" s:x="100px" s:y="50px" s:width="400px" s:height="200px">
      <button id="a" s:position="absolute" s:x="50%" s:y="50%" s:width="40px" s:height="20px" s:anchor="center" s:navRight="b"
        s:backgroundImage="url('n.png') url('f.png')" s:backgroundFrame="1"/>
      <button id="b" s:position="absolute" s:x="0px" s:y="0px" s:width="10px" s:height="10px"/>
      <button id="gone" s:display="none" s:width="400px" s:height="200px"/></div>''');
    final a = p.boxes((_) => null).firstWhere((b) => b.node.id == 'a');
    expect(a.rect, const Rect.fromLTWH(280, 140, 40, 20));
    expect(a.image, 'file:///dvddisc/ADV_OBJ/a.aca/f.png');
    expect(p.at(const Offset(300, 150), (_) => null)!.id, 'a');
    expect(p.at(const Offset(200, 200), (_) => null), isNull);
    expect(p.navigate('Down'), isTrue);
    expect(p.focused!.id, 'a');
    p.navigate('Right');
    expect(p.focused!.id, 'b');
    p.navigate('Down'); // none named: the nearest
    expect(p.focused!.id, 'a');
    expect(p.canSelect(p.byId('gone')!), isFalse);
  });

  test('times', () {
    expect(hdTime('300ms'), 0.3);
    expect(hdTime('00:01:02:30'), 62.5);
    expect(hdTime('30f'), 0.5);
    expect(hdTime('x'), isNull);
    expect(hdTimeText(62.5), '00:01:02:30');
    expect(between(['0', '1'], 0.5), '0.5');
    expect(between(['#000000', '#ffffff'], 0.5), '#808080');
  });
}
