/// The pages of an HD DVD's menus as a tree of elements.
///
/// Everything here comes from a disc and is untrusted: sizes and nesting are
/// bounded, and a page that can't be read is an empty one.
library;

import 'dart:convert';
import 'dart:typed_data';

const _maxNodes = 60000, _maxDepth = 60, maxPage = 4 << 20;

/// The names of the namespaces attributes are in, as prefixes: what the page
/// itself calls them doesn't matter.
String _space(String uri) => uri.endsWith('#style') ? 'style:' : uri.endsWith('#state') ? 'state:' : '';

class HdNode {
  HdNode(this.name, [this.text]);

  /// The element's name without a prefix; '#text' for text.
  final String name;
  String? text;
  HdNode? parent;
  final List<HdNode> children = [];

  /// By name, with 'style:' or 'state:' in front of those.
  final Map<String, String> attrs = {};

  /// Set by script: over everything else.
  final Map<String, String> script = {};

  /// Set by an animation the script started (see HdPage.animate).
  final Map<String, String> moving = {};

  /// Set by the page's timing, now.
  Map<String, String> timed = const {};

  /// A number for the script to name it by.
  int handle = 0;

  bool get isText => name == '#text';
  String? get id => attrs['id'];

  void add(HdNode n, [int? at]) {
    n.parent?.children.remove(n);
    n.parent = this;
    at == null || at > children.length ? children.add(n) : children.insert(at, n);
  }

  void remove() {
    parent?.children.remove(this);
    parent = null;
  }

  bool within(HdNode other) {
    for (HdNode? n = this; n != null; n = n.parent) {
      if (identical(n, other)) return true;
    }
    return false;
  }

  Iterable<HdNode> get all sync* {
    yield this;
    for (final c in children) {
      yield* c.all;
    }
  }

  String get words => isText ? text ?? '' : children.map((c) => c.words).join();

  /// The address its files' names are relative to.
  String? get base {
    for (HdNode? n = this; n != null; n = n.parent) {
      final b = n.attrs['xml:base'];
      if (b != null) return b;
    }
    return null;
  }

  HdNode copy(bool deep) {
    final n = HdNode(name, text)..attrs.addAll(attrs);
    if (deep) {
      for (final c in children) {
        n.add(c.copy(true));
      }
    }
    return n;
  }
}

/// The text of a page: UTF-16 or UTF-8, with or without a mark saying which.
String decodePage(Uint8List b) {
  if (b.length > maxPage) return '';
  if (b.length >= 2) {
    final le = b[0] == 0xff && b[1] == 0xfe || b[0] != 0 && b[1] == 0;
    final be = b[0] == 0xfe && b[1] == 0xff || b[0] == 0 && b[1] != 0;
    if (le || be) {
      final d = ByteData.sublistView(b);
      final s = String.fromCharCodes([for (var i = 0; i + 1 < b.length; i += 2) d.getUint16(i, le ? Endian.little : Endian.big)]);
      return s.startsWith('\ufeff') ? s.substring(1) : s;
    }
  }
  final s = utf8.decode(b, allowMalformed: true);
  return s.startsWith('\ufeff') ? s.substring(1) : s;
}

final _attr = RegExp(r'''([^\s=/>"']+)\s*=\s*(?:"([^"]*)"|'([^']*)')''');
final _entity = RegExp(r'&(#x[0-9a-fA-F]{1,6}|#[0-9]{1,7}|\w{1,8});');

String _plain(String s) => !s.contains('&')
    ? s
    : s.replaceAllMapped(_entity, (m) {
        final e = m[1]!;
        if (e.startsWith('#')) {
          final n = e.startsWith('#x') ? int.parse(e.substring(2), radix: 16) : int.parse(e.substring(1));
          return n > 0 && n <= 0x10ffff && (n < 0xd800 || n > 0xdfff) ? String.fromCharCode(n) : '';
        }
        return const {'lt': '<', 'gt': '>', 'amp': '&', 'quot': '"', 'apos': "'"}[e] ?? m[0]!;
      });

/// Read a page. Null when it isn't one.
HdNode? parsePage(String s) {
  final top = HdNode('#document');
  var at = top, depth = 0, nodes = 0, i = 0;
  // Prefix -> namespace, per open element.
  final spaces = <Map<String, String>>[
    {'style': 'style:', 'state': 'state:', 'xml': 'xml:'}
  ];
  void words(String t) {
    if (at == top || t.trim().isEmpty) return;
    if (++nodes > _maxNodes) throw const FormatException('too large');
    at.add(HdNode('#text', _plain(t)));
  }

  try {
    while (i < s.length) {
      final lt = s.indexOf('<', i);
      if (lt < 0) break;
      if (lt > i) words(s.substring(i, lt));
      if (s.startsWith('<!--', lt)) {
        final e = s.indexOf('-->', lt + 4);
        if (e < 0) break;
        i = e + 3;
      } else if (s.startsWith('<![CDATA[', lt)) {
        final e = s.indexOf(']]>', lt + 9);
        if (e < 0) break;
        if (at != top && ++nodes <= _maxNodes) at.add(HdNode('#text', s.substring(lt + 9, e)));
        i = e + 3;
      } else if (s.startsWith('<?', lt) || s.startsWith('<!', lt)) {
        final e = s.indexOf('>', lt);
        if (e < 0) break;
        i = e + 1;
      } else if (s.startsWith('</', lt)) {
        final e = s.indexOf('>', lt);
        if (e < 0) break;
        final n = s.substring(lt + 2, e).trim().split(':').last;
        if (at.name != n) return null;
        at = at.parent!;
        spaces.removeLast();
        depth--;
        i = e + 1;
      } else {
        // The end of the tag, past any '>' in an attribute.
        var e = lt + 1;
        String? quote;
        for (; e < s.length; e++) {
          final c = s[e];
          if (quote != null) {
            if (c == quote) quote = null;
          } else if (c == '"' || c == "'") {
            quote = c;
          } else if (c == '>') {
            break;
          }
        }
        if (e >= s.length) break;
        final tag = s.substring(lt + 1, e);
        final cut = tag.indexOf(RegExp(r'[\s/]'));
        final name = (cut < 0 ? tag : tag.substring(0, cut)).split(':').last;
        if (name.isEmpty || ++nodes > _maxNodes || depth >= _maxDepth) return null;
        final n = HdNode(name);
        final found = <String, String>{};
        if (cut >= 0) {
          for (final m in _attr.allMatches(tag.substring(cut))) {
            found[m[1]!] = _plain(m[2] ?? m[3]!);
          }
        }
        final space = {...spaces.last};
        found.forEach((k, v) {
          if (k.startsWith('xmlns:')) space[k.substring(6)] = _space(v);
        });
        found.forEach((k, v) {
          if (k == 'xmlns' || k.startsWith('xmlns:')) return;
          final c = k.indexOf(':');
          n.attrs[c < 0 ? k : '${space[k.substring(0, c)] ?? ''}${k.substring(c + 1)}'] = v;
        });
        at.add(n);
        if (!tag.endsWith('/')) {
          at = n;
          spaces.add(space);
          depth++;
        }
        i = e + 1;
      }
    }
  } on FormatException {
    return null;
  }
  final root = top.children.where((n) => !n.isText).firstOrNull;
  if (root == null || depth != 0) return null;
  root.remove();
  return root;
}
