import 'dart:ffi';
import 'dart:io' show File, Platform;

import 'package:ffi/ffi.dart';

import 'gamepad.dart';

// SDL 3's gamepad buttons and axes, as its headers number them.
const _south = 0, _east = 1, _west = 2, _north = 3;
const _back = 4, _guide = 5, _start = 6, _leftStick = 7, _rightStick = 8;
const _leftShoulder = 9, _rightShoulder = 10;
const _dpadUp = 11, _dpadDown = 12, _dpadLeft = 13, _dpadRight = 14;
const _buttonCount = 15;
const _leftX = 0, _leftY = 1, _leftTrigger = 4, _rightTrigger = 5;
const _axisCount = 6;

const _buttonBits = <int, int>{
  _south: PadState.a,
  _east: PadState.b,
  _west: PadState.x,
  _north: PadState.y,
  _back: PadState.back,
  _guide: PadState.guide,
  _start: PadState.start,
  _leftStick: PadState.leftThumb,
  _rightStick: PadState.rightThumb,
  _leftShoulder: PadState.leftShoulder,
  _rightShoulder: PadState.rightShoulder,
  _dpadUp: PadState.dpadUp,
  _dpadDown: PadState.dpadDown,
  _dpadLeft: PadState.dpadLeft,
  _dpadRight: PadState.dpadRight,
};

/// One SDL reading as a [PadState]: SDL's buttons in SDL's order, and its
/// axes (sticks −32768–32767 with down positive, triggers 0–32767).
PadState padStateFromSdl(List<bool> buttons, List<int> axes) {
  var bits = 0;
  _buttonBits.forEach((i, bit) {
    if (i < buttons.length && buttons[i]) bits |= bit;
  });
  int axis(int i) => i < axes.length ? axes[i] : 0;
  int clamp(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);
  int trigger(int v) => clamp(v, 0, 32767) * 255 ~/ 32767;
  return PadState(
    bits,
    leftTrigger: trigger(axis(_leftTrigger)),
    rightTrigger: trigger(axis(_rightTrigger)),
    stickX: clamp(axis(_leftX), -32768, 32767),
    // SDL's stick is down-positive; PadState's is up-positive.
    stickY: -clamp(axis(_leftY), -32767, 32767),
  );
}

typedef _VoidC = Void Function();
typedef _VoidD = void Function();

/// Linux: pads through SDL 3, which gives every known pad the same
/// Xbox-style layout. Uses the SDL in the bundle's lib folder, or the
/// system's. Always called from the same thread.
class SdlPads implements PadSource {
  SdlPads._(DynamicLibrary l)
      : _pump = l.lookupFunction<_VoidC, _VoidD>('SDL_PumpEvents'),
        _update = l.lookupFunction<_VoidC, _VoidD>('SDL_UpdateGamepads'),
        _flush = l.lookupFunction<Void Function(Uint32, Uint32), void Function(int, int)>('SDL_FlushEvents'),
        _getGamepads =
            l.lookupFunction<Pointer<Uint32> Function(Pointer<Int32>), Pointer<Uint32> Function(Pointer<Int32>)>(
                'SDL_GetGamepads'),
        _free = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('SDL_free'),
        _open = l.lookupFunction<Pointer<Void> Function(Uint32), Pointer<Void> Function(int)>('SDL_OpenGamepad'),
        _closePad = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('SDL_CloseGamepad'),
        _connected = l.lookupFunction<Bool Function(Pointer<Void>), bool Function(Pointer<Void>)>(
            'SDL_GamepadConnected'),
        _button = l.lookupFunction<Bool Function(Pointer<Void>, Int32), bool Function(Pointer<Void>, int)>(
            'SDL_GetGamepadButton'),
        _axis = l.lookupFunction<Int16 Function(Pointer<Void>, Int32), int Function(Pointer<Void>, int)>(
            'SDL_GetGamepadAxis'),
        _quit = l.lookupFunction<_VoidC, _VoidD>('SDL_Quit');

  static const _initGamepad = 0x00002000;

  static SdlPads? open() {
    final bundled = '${File(Platform.resolvedExecutable).parent.path}/lib/libSDL3.so.0';
    for (final name in [bundled, 'libSDL3.so.0']) {
      final DynamicLibrary lib;
      try {
        lib = DynamicLibrary.open(name);
      } on ArgumentError {
        continue;
      }
      try {
        final setHint = lib.lookupFunction<Bool Function(Pointer<Utf8>, Pointer<Utf8>),
            bool Function(Pointer<Utf8>, Pointer<Utf8>)>('SDL_SetHint');
        final init = lib.lookupFunction<Bool Function(Uint32), bool Function(int)>('SDL_Init');
        // The app's own signal handling stays as it is, and pads are read
        // whatever has focus here: BeamDisc stops reading when it loses focus.
        using((a) {
          setHint('SDL_NO_SIGNAL_HANDLERS'.toNativeUtf8(allocator: a), '1'.toNativeUtf8(allocator: a));
          setHint('SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS'.toNativeUtf8(allocator: a), '1'.toNativeUtf8(allocator: a));
        });
        final pads = SdlPads._(lib);
        if (!init(_initGamepad)) return null;
        return pads;
      } on ArgumentError {
        // An SDL without the functions above (not SDL 3).
        continue;
      }
    }
    return null;
  }

  final _VoidD _pump, _update, _quit;
  final void Function(int, int) _flush;
  final Pointer<Uint32> Function(Pointer<Int32>) _getGamepads;
  final void Function(Pointer<Void>) _free, _closePad;
  final Pointer<Void> Function(int) _open;
  final bool Function(Pointer<Void>) _connected;
  final bool Function(Pointer<Void>, int) _button;
  final int Function(Pointer<Void>, int) _axis;

  // Open pads by SDL instance id.
  final _pads = <int, Pointer<Void>>{};
  final _buttons = List<bool>.filled(_buttonCount, false);
  final _axes = List<int>.filled(_axisCount, 0);

  @override
  List<PadState> read({required bool scan}) {
    _pump();
    _update();
    // Nothing reads SDL's event queue; empty it so it doesn't grow.
    _flush(0, 0xFFFF);
    if (scan) _rescan();
    final out = <PadState>[];
    for (final id in _pads.keys.toList()) {
      final pad = _pads[id]!;
      if (!_connected(pad)) {
        _closePad(pad);
        _pads.remove(id);
        continue;
      }
      for (var i = 0; i < _buttonCount; i++) {
        _buttons[i] = _button(pad, i);
      }
      for (var i = 0; i < _axisCount; i++) {
        _axes[i] = _axis(pad, i);
      }
      out.add(padStateFromSdl(_buttons, _axes));
    }
    return out;
  }

  void _rescan() {
    using((a) {
      final count = a<Int32>();
      final ids = _getGamepads(count);
      if (ids == nullptr) return;
      final now = <int>{for (var i = 0; i < count.value; i++) ids[i]};
      _free(ids.cast());
      for (final id in now) {
        if (_pads.containsKey(id)) continue;
        final pad = _open(id);
        if (pad != nullptr) _pads[id] = pad;
      }
    });
  }

  @override
  void close() {
    for (final p in _pads.values) {
      _closePad(p);
    }
    _pads.clear();
    _quit();
  }
}
