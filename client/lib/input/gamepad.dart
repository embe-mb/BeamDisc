import 'dart:async';
import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'sdl_gamepad.dart';

export 'sdl_gamepad.dart' show SdlPads, padStateFromSdl;

/// Gamepads on Windows and Linux. Flutter only reports gamepad buttons on
/// Android, so on the desktop this reads the pads itself (XInput on Windows,
/// SDL on Linux) and turns their buttons into the same key events Android
/// sends: gameButtonA, gameButtonB, …, with the d-pad and left stick as
/// arrow keys. The events go to the focused widget the way a keyboard's do,
/// so every screen handles them without knowing where they came from.
class Gamepad with WidgetsBindingObserver {
  Gamepad._(this._source);

  static Gamepad? _instance;

  /// A pad was the last thing used, rather than the mouse or a finger.
  static final inUse = ValueNotifier<bool>(false)..addListener(_showFocus);

  /// Flutter hides which control is chosen after a touch, and doesn't see the
  /// pad that is used next.
  static void _showFocus() => FocusManager.instance.highlightStrategy =
      inUse.value ? FocusHighlightStrategy.alwaysTraditional : FocusHighlightStrategy.automatic;

  /// Starts reading pads; does nothing where no pad library can be loaded.
  static void start() {
    if (_instance != null) return;
    final PadSource? source = Platform.isWindows
        ? XInputPads.open()
        : Platform.isLinux
            ? SdlPads.open()
            : null;
    if (source == null) return;
    final g = _instance = Gamepad._(source);
    WidgetsBinding.instance.addObserver(g);
    g._timer = Timer.periodic(const Duration(milliseconds: 16), (_) => g._tick());
  }

  final PadSource _source;
  final _translator = PadTranslator();
  final _clock = Stopwatch()..start();
  Timer? _timer;
  Duration _lastScan = -const Duration(days: 1);
  bool _active = true;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only the window in front gets the pad; let go of everything when it
    // loses focus so nothing is left held down.
    _active = state == AppLifecycleState.resumed;
    if (!_active) _send(_translator.update(PadState.idle, _clock.elapsed));
  }

  void _tick() {
    if (!_active) return;
    final now = _clock.elapsed;
    // Looking for newly connected pads is slow on some systems, so it is
    // done every couple of seconds rather than every reading.
    final scan = now - _lastScan > const Duration(seconds: 2);
    if (scan) _lastScan = now;
    var merged = PadState.idle;
    for (final s in _source.read(scan: scan)) {
      merged = merged.merge(s);
    }
    _send(_translator.update(merged, now));
  }

  void _send(List<KeyEvent> events) {
    if (events.any((e) => e is KeyDownEvent)) inUse.value = true;
    for (final e in events) {
      dispatchKeyToFocus(e);
    }
  }

  void dispose() {
    _timer?.cancel();
    _source.close();
    WidgetsBinding.instance.removeObserver(this);
    _instance = null;
  }
}

/// Where pad readings come from: the system's pad library.
abstract interface class PadSource {
  /// The connected pads, read now; with [scan], newly connected ones too.
  List<PadState> read({required bool scan});
  void close();
}

/// Windows: XInput's four slots.
class XInputPads implements PadSource {
  XInputPads._(this._xinput);

  static XInputPads? open() {
    final x = XInput.open();
    return x == null ? null : XInputPads._(x);
  }

  final XInput _xinput;
  // Slots with a pad in them. Asking an empty slot is slow, so those are
  // only looked at again when scanning.
  final _connected = List<bool>.filled(4, false);

  @override
  List<PadState> read({required bool scan}) {
    final out = <PadState>[];
    for (var i = 0; i < 4; i++) {
      if (!_connected[i] && !scan) continue;
      final s = _xinput.read(i);
      _connected[i] = s != null;
      if (s != null) out.add(s);
    }
    return out;
  }

  @override
  void close() {}
}

/// Offers [e] to the focused node and then each of its ancestors, the way
/// Flutter delivers a real key press, until one handles it. Keys nothing
/// handles fall back to what they mean: arrows move focus, A activates, B
/// dismisses (a dialog) or goes back a page.
KeyEventResult dispatchKeyToFocus(KeyEvent e) {
  final primary = FocusManager.instance.primaryFocus;
  if (primary == null) return KeyEventResult.ignored;
  for (final node in [primary, ...primary.ancestors]) {
    final handler = node.onKeyEvent;
    if (handler == null) continue;
    final r = handler(node, e);
    if (r == KeyEventResult.handled) return r;
    if (r == KeyEventResult.skipRemainingHandlers) return KeyEventResult.ignored;
  }
  if (e is KeyUpEvent) return KeyEventResult.ignored;
  final ctx = primary.context;
  final k = e.logicalKey;
  final dir = switch (k) {
    LogicalKeyboardKey.arrowUp => TraversalDirection.up,
    LogicalKeyboardKey.arrowDown => TraversalDirection.down,
    LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
    LogicalKeyboardKey.arrowRight => TraversalDirection.right,
    _ => null,
  };
  if (dir != null) {
    primary.focusInDirection(dir);
    return KeyEventResult.handled;
  }
  if (ctx == null) return KeyEventResult.ignored;
  if (k == LogicalKeyboardKey.gameButtonA && e is KeyDownEvent) {
    return Actions.maybeInvoke(ctx, const ActivateIntent()) == null ? KeyEventResult.ignored : KeyEventResult.handled;
  }
  if (k == LogicalKeyboardKey.gameButtonB && e is KeyDownEvent) {
    if (Actions.maybeInvoke(ctx, const DismissIntent()) != null) return KeyEventResult.handled;
    Navigator.maybeOf(ctx)?.maybePop();
    return KeyEventResult.handled;
  }
  return KeyEventResult.ignored;
}

/// One reading of a pad: XInput's button bits, triggers and left stick.
/// [guide] is a bit XInput itself never sets; SDL reports that button.
@immutable
class PadState {
  const PadState(this.buttons, {this.leftTrigger = 0, this.rightTrigger = 0, this.stickX = 0, this.stickY = 0});
  final int buttons;
  final int leftTrigger, rightTrigger; // 0–255
  final int stickX, stickY; // −32768–32767, up is positive

  static const idle = PadState(0);

  // XInput button bits.
  static const dpadUp = 0x0001, dpadDown = 0x0002, dpadLeft = 0x0004, dpadRight = 0x0008;
  static const start = 0x0010, back = 0x0020, leftThumb = 0x0040, rightThumb = 0x0080;
  static const leftShoulder = 0x0100, rightShoulder = 0x0200, guide = 0x0400;
  static const a = 0x1000, b = 0x2000, x = 0x4000, y = 0x8000;

  /// Several pads at once act as one.
  PadState merge(PadState o) => PadState(
        buttons | o.buttons,
        leftTrigger: leftTrigger > o.leftTrigger ? leftTrigger : o.leftTrigger,
        rightTrigger: rightTrigger > o.rightTrigger ? rightTrigger : o.rightTrigger,
        stickX: stickX.abs() > o.stickX.abs() ? stickX : o.stickX,
        stickY: stickY.abs() > o.stickY.abs() ? stickY : o.stickY,
      );
}

/// Turns successive pad readings into key down, repeat and up events.
/// Arrows repeat while held, like a keyboard's; buttons don't.
class PadTranslator {
  static const repeatDelay = Duration(milliseconds: 450);
  static const repeatEvery = Duration(milliseconds: 120);

  /// How far the stick or a trigger must go before it counts.
  static const stickThreshold = 20000;
  static const triggerThreshold = 100;

  static const _buttons = <int, (LogicalKeyboardKey, PhysicalKeyboardKey)>{
    PadState.a: (LogicalKeyboardKey.gameButtonA, PhysicalKeyboardKey.gameButtonA),
    PadState.b: (LogicalKeyboardKey.gameButtonB, PhysicalKeyboardKey.gameButtonB),
    PadState.x: (LogicalKeyboardKey.gameButtonX, PhysicalKeyboardKey.gameButtonX),
    PadState.y: (LogicalKeyboardKey.gameButtonY, PhysicalKeyboardKey.gameButtonY),
    PadState.leftShoulder: (LogicalKeyboardKey.gameButtonLeft1, PhysicalKeyboardKey.gameButtonLeft1),
    PadState.rightShoulder: (LogicalKeyboardKey.gameButtonRight1, PhysicalKeyboardKey.gameButtonRight1),
    PadState.start: (LogicalKeyboardKey.gameButtonStart, PhysicalKeyboardKey.gameButtonStart),
    PadState.back: (LogicalKeyboardKey.gameButtonSelect, PhysicalKeyboardKey.gameButtonSelect),
    PadState.guide: (LogicalKeyboardKey.gameButtonMode, PhysicalKeyboardKey.gameButtonMode),
    PadState.leftThumb: (LogicalKeyboardKey.gameButtonThumbLeft, PhysicalKeyboardKey.gameButtonThumbLeft),
    PadState.rightThumb: (LogicalKeyboardKey.gameButtonThumbRight, PhysicalKeyboardKey.gameButtonThumbRight),
    PadState.dpadUp: (LogicalKeyboardKey.arrowUp, PhysicalKeyboardKey.arrowUp),
    PadState.dpadDown: (LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown),
    PadState.dpadLeft: (LogicalKeyboardKey.arrowLeft, PhysicalKeyboardKey.arrowLeft),
    PadState.dpadRight: (LogicalKeyboardKey.arrowRight, PhysicalKeyboardKey.arrowRight),
  };

  static final _arrows = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
  };

  // Keys held now, and when each next repeats.
  final _held = <LogicalKeyboardKey, (PhysicalKeyboardKey, Duration)>{};

  Set<(LogicalKeyboardKey, PhysicalKeyboardKey)> _pressed(PadState s) {
    final out = <(LogicalKeyboardKey, PhysicalKeyboardKey)>{};
    _buttons.forEach((bit, key) {
      if (s.buttons & bit != 0) out.add(key);
    });
    if (s.leftTrigger >= triggerThreshold) {
      out.add((LogicalKeyboardKey.gameButtonLeft2, PhysicalKeyboardKey.gameButtonLeft2));
    }
    if (s.rightTrigger >= triggerThreshold) {
      out.add((LogicalKeyboardKey.gameButtonRight2, PhysicalKeyboardKey.gameButtonRight2));
    }
    // The stick counts as one arrow at a time: whichever way it leans most.
    final ax = s.stickX.abs(), ay = s.stickY.abs();
    if (ax >= stickThreshold || ay >= stickThreshold) {
      if (ax > ay) {
        out.add(s.stickX > 0
            ? (LogicalKeyboardKey.arrowRight, PhysicalKeyboardKey.arrowRight)
            : (LogicalKeyboardKey.arrowLeft, PhysicalKeyboardKey.arrowLeft));
      } else {
        out.add(s.stickY > 0
            ? (LogicalKeyboardKey.arrowUp, PhysicalKeyboardKey.arrowUp)
            : (LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown));
      }
    }
    return out;
  }

  List<KeyEvent> update(PadState s, Duration now) {
    final pressed = _pressed(s);
    final logical = {for (final p in pressed) p.$1};
    final events = <KeyEvent>[];
    for (final k in _held.keys.toList()) {
      if (logical.contains(k)) continue;
      events.add(KeyUpEvent(physicalKey: _held[k]!.$1, logicalKey: k, timeStamp: now));
      _held.remove(k);
    }
    for (final (k, phys) in pressed) {
      final held = _held[k];
      if (held == null) {
        events.add(KeyDownEvent(physicalKey: phys, logicalKey: k, timeStamp: now));
        _held[k] = (phys, _arrows.contains(k) ? now + repeatDelay : const Duration(days: 365000));
      } else if (now >= held.$2) {
        events.add(KeyRepeatEvent(physicalKey: phys, logicalKey: k, timeStamp: now));
        _held[k] = (phys, now + repeatEvery);
      }
    }
    return events;
  }
}

typedef _GetStateC = Uint32 Function(Uint32 user, Pointer<Uint8> state);
typedef _GetStateDart = int Function(int user, Pointer<Uint8> state);

/// XInputGetState from the system's XInput library.
class XInput {
  XInput._(this._getState) : _buf = calloc<Uint8>(16);

  final _GetStateDart _getState;
  final Pointer<Uint8> _buf;

  static XInput? open() {
    for (final name in const ['xinput1_4.dll', 'xinput9_1_0.dll', 'xinput1_3.dll']) {
      try {
        final lib = DynamicLibrary.open(name);
        return XInput._(lib.lookupFunction<_GetStateC, _GetStateDart>('XInputGetState'));
      } on ArgumentError {
        continue;
      }
    }
    return null;
  }

  /// The pad in slot [user] (0–3), or null if there is none.
  PadState? read(int user) {
    if (_getState(user, _buf) != 0) return null;
    // XINPUT_STATE: packet number (4 bytes), then XINPUT_GAMEPAD.
    final d = ByteData.sublistView(_buf.asTypedList(16));
    return PadState(
      d.getUint16(4, Endian.little),
      leftTrigger: d.getUint8(6),
      rightTrigger: d.getUint8(7),
      stickX: d.getInt16(8, Endian.little),
      stickY: d.getInt16(10, Endian.little),
    );
  }
}
