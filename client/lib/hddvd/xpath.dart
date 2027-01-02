/// The expressions that start and stop what happens on an HD DVD's page:
/// XPath 1.0 without axes, plus the functions about an element's state and
/// style.
library;

import 'dom.dart';

/// What an expression can ask about.
abstract class XContext {
  HdNode get root;
  HdNode? byId(String id);
  List<HdNode> byClass(String name);

  /// '$name'
  Object variable(String name);

  /// 'state:focused' or 'style:x' of an element, as it is now.
  String property(HdNode n, String name);

  /// What the element being timed acts on (defaultNode()).
  List<HdNode> get defaults;
}

/// An attribute picked by '@name'.
class XAttr {
  XAttr(this.node, this.name, this.value);
  final HdNode node;
  final String name, value;
}

typedef _Eval = Object Function(XContext x, Object? self, int at, int of);

final _token = RegExp(r'''\s*(//|::|\.\.|!=|<=|>=|\$[\w\-.]+|[\w][\w\-.]*(?::(?!:)[\w][\w\-.]*)?|"[^"]*"|'[^']*'|[()\[\]@,/|+\-=<>*.])''');

class XPath {
  XPath._(this._run);
  final _Eval _run;

  static final _known = <String, XPath?>{};

  /// Null when it can't be understood.
  static XPath? parse(String s) {
    if (_known.length > 20000) _known.clear();
    return _known.putIfAbsent(s, () {
      if (s.length > 8000) return null;
      try {
        return XPath._(_Parser(s).all());
      } on FormatException {
        return null;
      }
    });
  }

  Object eval(XContext x, [HdNode? self]) {
    try {
      return _run(x, self ?? x.root, 1, 1);
    } on StackOverflowError {
      return false;
    }
  }
}

String xString(Object v) {
  if (v is String) return v;
  if (v is bool) return v ? 'true' : 'false';
  if (v is double) {
    if (v.isNaN) return 'NaN';
    if (v.isInfinite) return v > 0 ? 'Infinity' : '-Infinity';
    return v == v.truncateToDouble() && v.abs() < 1e15 ? v.toInt().toString() : v.toString();
  }
  final l = v as List;
  return l.isEmpty ? '' : _value(l.first);
}

String _value(Object n) => n is XAttr ? n.value : (n as HdNode).words;

double xNumber(Object v) {
  if (v is double) return v;
  if (v is bool) return v ? 1 : 0;
  final s = xString(v).trim();
  return RegExp(r'^-?(\d+\.?\d*|\.\d+)$').hasMatch(s) ? double.parse(s) : double.nan;
}

bool xBool(Object v) => switch (v) {
      bool b => b,
      double d => d != 0 && !d.isNaN,
      String s => s.isNotEmpty,
      List l => l.isNotEmpty,
      _ => false,
    };

bool _compare(String op, Object a, Object b) {
  bool test(Object a, Object b) {
    if (op == '=' || op == '!=') {
      final same = a is bool || b is bool
          ? xBool(a) == xBool(b)
          : a is double || b is double
              ? xNumber(a) == xNumber(b)
              : xString(a) == xString(b);
      return same == (op == '=');
    }
    final x = xNumber(a), y = xNumber(b);
    return switch (op) { '<' => x < y, '>' => x > y, '<=' => x <= y, _ => x >= y };
  }

  if (a is List && b is bool || a is bool && b is List) return test(xBool(a), xBool(b));
  if (a is List) return a.any((n) => _compare(op, _value(n as Object), b));
  if (b is List) return b.any((n) => test(a, _value(n as Object)));
  return test(a, b);
}

class _Parser {
  _Parser(String s) {
    var i = 0;
    while (i < s.length) {
      final m = _token.matchAsPrefix(s, i);
      if (m == null) {
        if (s.substring(i).trim().isEmpty) break;
        throw const FormatException();
      }
      t.add(m[1]!);
      i = m.end;
    }
  }
  final List<String> t = [];
  int i = 0, deep = 0;

  String get now => i < t.length ? t[i] : '';
  String get next => i + 1 < t.length ? t[i + 1] : '';
  bool take(String s) => now == s && ++i > 0;
  void need(String s) {
    if (!take(s)) throw const FormatException();
  }

  _Eval all() {
    final e = or();
    if (i != t.length) throw const FormatException();
    return e;
  }

  _Eval or() {
    if (++deep > 60) throw const FormatException();
    var a = and();
    while (take('or')) {
      final l = a, r = and();
      a = (x, s, p, n) => xBool(l(x, s, p, n)) || xBool(r(x, s, p, n));
    }
    deep--;
    return a;
  }

  _Eval and() {
    var a = compare();
    while (take('and')) {
      final l = a, r = compare();
      a = (x, s, p, n) => xBool(l(x, s, p, n)) && xBool(r(x, s, p, n));
    }
    return a;
  }

  _Eval compare() {
    var a = sum();
    while (const {'=', '!=', '<', '>', '<=', '>='}.contains(now)) {
      final op = t[i++], l = a, r = sum();
      a = (x, s, p, n) => _compare(op, l(x, s, p, n), r(x, s, p, n));
    }
    return a;
  }

  _Eval sum() {
    var a = times();
    while (now == '+' || now == '-') {
      final op = t[i++], l = a, r = times();
      a = (x, s, p, n) {
        final u = xNumber(l(x, s, p, n)), v = xNumber(r(x, s, p, n));
        return op == '+' ? u + v : u - v;
      };
    }
    return a;
  }

  _Eval times() {
    var a = minus();
    while (now == '*' || now == 'div' || now == 'mod') {
      final op = t[i++], l = a, r = minus();
      a = (x, s, p, n) {
        final u = xNumber(l(x, s, p, n)), v = xNumber(r(x, s, p, n));
        return switch (op) { '*' => u * v, 'div' => u / v, _ => v == 0 ? double.nan : u.remainder(v) };
      };
    }
    return a;
  }

  _Eval minus() {
    if (take('-')) {
      final a = minus();
      return (x, s, p, n) => -xNumber(a(x, s, p, n));
    }
    var a = path();
    while (take('|')) {
      final l = a, r = path();
      a = (x, s, p, n) {
        final u = l(x, s, p, n), v = r(x, s, p, n);
        return u is List && v is List ? <Object>{...u.cast<Object>(), ...v.cast<Object>()}.toList() : false;
      };
    }
    return a;
  }

  _Eval path() {
    final c = now;
    _Eval? from;
    if (c == '(') {
      i++;
      from = or();
      need(')');
      from = filters(from);
    } else if (c.startsWith(r'$')) {
      i++;
      final name = c.substring(1);
      from = filters((x, _, __, ___) => x.variable(name));
    } else if (c.startsWith('"') || c.startsWith("'")) {
      i++;
      final v = c.substring(1, c.length - 1);
      return (_, __, ___, ____) => v;
    } else if (RegExp(r'^\d').hasMatch(c)) {
      i++;
      final v = double.tryParse(c);
      if (v == null) throw const FormatException();
      return (_, __, ___, ____) => v;
    } else if (next == '(' && c != 'text' && c != 'node') {
      from = filters(call());
    }
    if (from == null) {
      if (now == '/' || now == '//') {
        final all = t[i++] == '//';
        if (!all && !_startsStep) return (x, _, __, ___) => [_top(x.root)];
        from = step((x, _, __, ___) => [_top(x.root)], all);
      } else {
        if (!_startsStep) throw const FormatException();
        from = step((x, s, __, ___) => s == null ? const [] : [s], false);
      }
    }
    while (now == '/' || now == '//') {
      from = step(from!, t[i++] == '//');
    }
    return from!;
  }

  /// The document above the root element, so '/root' finds it.
  static HdNode _top(HdNode root) => HdNode('#document')..children.add(root);

  bool get _startsStep => now == '@' || now == '*' || now == '.' || now == '..' || RegExp(r'^[A-Za-z_]').hasMatch(now);

  _Eval step(_Eval from, bool anywhere) {
    bool Function(HdNode)? test;
    var up = false, self = false;
    if (take('@')) {
      final name = t[i++];
      return filters((x, s, p, n) => [
            for (final e in _nodes(from(x, s, p, n)))
              for (final d in anywhere ? e.all : [e])
                for (final a in d.attrs.entries)
                  if (name == '*' || a.key == name) XAttr(d, a.key, a.value)
          ]);
    }
    if (take('..')) {
      up = true;
    } else if (take('.')) {
      self = true;
    } else {
      final name = t[i++];
      if ((name == 'text' || name == 'node') && take('(')) {
        need(')');
        test = name == 'text' ? (n) => n.isText : (_) => true;
      } else {
        test = name == '*' ? (n) => !n.isText : (n) => n.name == name.split(':').last;
      }
    }
    return filters((x, s, p, n) {
      final out = <HdNode>{};
      for (final e in _nodes(from(x, s, p, n))) {
        if (up) {
          if (e.parent != null) out.add(e.parent!);
        } else if (self) {
          out.addAll(anywhere ? e.all : [e]);
        } else {
          for (final c in anywhere ? e.all.skip(1) : e.children) {
            if (test!(c)) out.add(c);
          }
        }
      }
      return out.toList();
    });
  }

  static Iterable<HdNode> _nodes(Object v) => v is List ? v.whereType<HdNode>() : const [];

  _Eval filters(_Eval from) {
    while (take('[')) {
      final l = from, f = or();
      need(']');
      from = (x, s, p, n) {
        final v = l(x, s, p, n);
        if (v is! List) return const <Object>[];
        final out = <Object>[];
        for (var k = 0; k < v.length; k++) {
          final r = f(x, v[k] as Object, k + 1, v.length);
          if (r is double ? r == k + 1 : xBool(r)) out.add(v[k] as Object);
        }
        return out;
      };
    }
    return from;
  }

  _Eval call() {
    final name = t[i++];
    need('(');
    final a = <_Eval>[];
    if (now != ')') {
      do {
        a.add(or());
      } while (take(','));
    }
    need(')');
    _Eval str(String Function(List<String>) f, int least) {
      if (a.length < least) throw const FormatException();
      return (x, s, p, n) => f([for (final e in a) xString(e(x, s, p, n))]);
    }

    if (name.startsWith('state:') || name.startsWith('style:')) {
      return (x, s, p, n) {
        final o = a.isEmpty ? s : _nodes(a[0](x, s, p, n)).firstOrNull;
        if (o is! HdNode) return '';
        final v = x.property(o, name);
        // On or off, except what an element holds.
        return name.startsWith('state:') && name != 'state:value' ? v == 'true' || v == '1' : v;
      };
    }
    switch (name) {
      case 'true':
        return (_, __, ___, ____) => true;
      case 'false':
        return (_, __, ___, ____) => false;
      case 'not':
        return (x, s, p, n) => !xBool(a.single(x, s, p, n));
      case 'boolean':
        return (x, s, p, n) => xBool(a.single(x, s, p, n));
      case 'number':
        return (x, s, p, n) => a.isEmpty ? xNumber(s == null ? '' : _value(s)) : xNumber(a[0](x, s, p, n));
      case 'string':
        return (x, s, p, n) => a.isEmpty ? (s == null ? '' : _value(s)) : xString(a[0](x, s, p, n));
      case 'id':
        return (x, s, p, n) => [
              for (final i in xString(a.single(x, s, p, n)).split(RegExp(r'\s+')))
                if (x.byId(i) case final HdNode e) e
            ];
      case 'class':
        return (x, s, p, n) => x.byClass(xString(a.single(x, s, p, n)));
      case 'defaultNode':
        return (x, _, __, ___) => x.defaults;
      case 'count':
        return (x, s, p, n) {
          final v = a.single(x, s, p, n);
          return v is List ? v.length.toDouble() : 0.0;
        };
      case 'position':
        return (_, __, p, ___) => p.toDouble();
      case 'last':
        return (_, __, ___, n) => n.toDouble();
      case 'name' || 'local-name':
        return (x, s, p, n) => s is HdNode ? s.name : '';
      case 'concat':
        return str((v) => v.join(), 2);
      case 'contains':
        if (a.length != 2) throw const FormatException();
        return (x, s, p, n) => xString(a[0](x, s, p, n)).contains(xString(a[1](x, s, p, n)));
      case 'starts-with':
        if (a.length != 2) throw const FormatException();
        return (x, s, p, n) => xString(a[0](x, s, p, n)).startsWith(xString(a[1](x, s, p, n)));
      case 'string-length':
        return (x, s, p, n) => xString(a.single(x, s, p, n)).length.toDouble();
      case 'normalize-space':
        return str((v) => v[0].trim().replaceAll(RegExp(r'\s+'), ' '), 1);
      case 'substring-before':
        return str((v) => v[0].contains(v[1]) ? v[0].substring(0, v[0].indexOf(v[1])) : '', 2);
      case 'substring-after':
        return str((v) => v[0].contains(v[1]) ? v[0].substring(v[0].indexOf(v[1]) + v[1].length) : '', 2);
      case 'substring':
        if (a.length < 2) throw const FormatException();
        return (x, s, p, n) {
          final v = xString(a[0](x, s, p, n));
          final from = xNumber(a[1](x, s, p, n)).roundToDouble();
          final to = a.length > 2 ? from + xNumber(a[2](x, s, p, n)).roundToDouble() : double.infinity;
          return String.fromCharCodes([
            for (var k = 0; k < v.length; k++)
              if (k + 1 >= from && k + 1 < to) v.codeUnitAt(k)
          ]);
        };
      case 'floor' || 'ceiling' || 'round':
        return (x, s, p, n) {
          final v = xNumber(a.single(x, s, p, n));
          if (!v.isFinite) return v;
          return name == 'floor' ? v.floorToDouble() : name == 'round' ? (v + 0.5).floorToDouble() : v.ceilToDouble();
        };
    }
    throw const FormatException();
  }
}
