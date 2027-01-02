/// The script engine (client/native/hdi): one per application of the disc.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../dev_env.dart';

typedef _HostC = Pointer<Utf8> Function(Int64, Pointer<Utf8>, Pointer<Utf8>);

class HdScriptError implements Exception {
  HdScriptError(this.message);
  final String message;
  @override
  String toString() => message;
}

class _Lib {
  _Lib(DynamicLibrary l)
      : make = l.lookupFunction<Pointer<Void> Function(Int64, Pointer<NativeFunction<_HostC>>, Int64),
            Pointer<Void> Function(int, Pointer<NativeFunction<_HostC>>, int)>('bdhdi_new'),
        run = l.lookupFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Int64, Pointer<Utf8>, Int64),
            Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, int, Pointer<Utf8>, int)>('bdhdi_run'),
        close = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('bdhdi_close'),
        alloc = l.lookupFunction<Pointer<Uint8> Function(Int64), Pointer<Uint8> Function(int)>('bdhdi_alloc'),
        free = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('bdhdi_free');
  final Pointer<Void> Function(int, Pointer<NativeFunction<_HostC>>, int) make;
  final Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, int, Pointer<Utf8>, int) run;
  final void Function(Pointer<Void>) close;
  final Pointer<Uint8> Function(int) alloc;
  final void Function(Pointer<Void>) free;
}

class HdEngine {
  HdEngine(this.host) {
    final l = _open();
    if (l == null) throw HdScriptError('no script engine');
    _id = _next++;
    _all[_id] = this;
    _ptr = l.make(_id, _callback.nativeFunction, 48 << 20);
    if (_ptr == nullptr) {
      _all.remove(_id);
      throw HdScriptError('the script engine did not start');
    }
  }

  /// Answers __host(name, json).
  final String? Function(String name, String json) host;

  static _Lib? _lib;
  static bool _tried = false;
  static final _all = <int, HdEngine>{};
  static int _next = 1;
  static final _callback = NativeCallable<_HostC>.isolateLocal(_call);

  /// Whether this build has the engine.
  static bool get available => _open() != null;

  static _Lib? _open() {
    if (_tried) return _lib;
    _tried = true;
    final name = Platform.isWindows ? 'beamdisc_hdi.dll' : 'libbeamdisc_hdi.so';
    final given = Platform.environment['BEAMDISC_HDI'];
    for (final p in [if (given != null) given, name, '${File(Platform.resolvedExecutable).parent.path}/lib/$name']) {
      try {
        return _lib = _Lib(DynamicLibrary.open(p));
      } catch (_) {}
    }
    return null;
  }

  static Pointer<Utf8> _call(int id, Pointer<Utf8> name, Pointer<Utf8> json) {
    try {
      final r = _all[id]?.host(name.toDartString(), json.toDartString());
      if (r == null) return nullptr;
      final b = utf8.encode(r);
      final p = _lib!.alloc(b.length + 1);
      if (p == nullptr) return nullptr;
      p.asTypedList(b.length + 1)
        ..setAll(0, b)
        ..[b.length] = 0;
      return p.cast();
    } catch (_) {
      return nullptr;
    }
  }

  late final int _id;
  late Pointer<Void> _ptr;
  int _running = 0;
  bool _ended = false;

  /// Run [code], for at most [ms]. Throws [HdScriptError].
  String run(String code, {String file = 'script', int ms = 2000}) {
    if (_ended || _ptr == nullptr) throw HdScriptError('ended');
    // A zero in the text would end it early.
    final b = Uint8List.fromList([...utf8.encode(code.replaceAll('\x00', ' ')), 0]);
    final c = malloc<Uint8>(b.length)..asTypedList(b.length).setAll(0, b);
    final f = file.toNativeUtf8();
    _running++;
    try {
      final r = _lib!.run(_ptr, c.cast(), b.length - 1, f, ms);
      if (r == nullptr) throw HdScriptError('out of memory');
      final bytes = r.cast<Uint8>().asTypedList(r.length);
      final s = utf8.decode(bytes, allowMalformed: true);
      _lib!.free(r.cast());
      if (s.startsWith('!')) throw HdScriptError(s.substring(1).trim());
      return s.substring(1);
    } finally {
      malloc.free(c);
      malloc.free(f);
      _running--;
      if (_ended) close();
    }
  }

  void close() {
    _ended = true;
    if (_running > 0 || _ptr == nullptr) return;
    _lib!.close(_ptr);
    _ptr = nullptr;
    _all.remove(_id);
  }
}

/// Whether HD DVDs play with their own menus. Developer aid:
/// BEAMDISC_HD_MENUS=0 turns them off.
bool get hdMenusOn => devEnv['BEAMDISC_HD_MENUS'] != '0' && HdEngine.available;
