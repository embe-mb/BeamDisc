import 'dart:async';
import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:isolate';

/// Hands memory the player has finished with back to the system, on Linux.
///
/// glibc keeps freed picture buffers in each of some hundred threads' own
/// pools, so a UHD grew with every change between menu and film. Having every
/// large buffer returned as it's freed (M_MMAP_THRESHOLD) costs far too much:
/// with a decoder that copies its pictures, each one's memory is then fetched
/// afresh and 4K drops frames. So it's done once, after a change of title.
class LinuxMemory {
  Timer? _timer;

  /// The disc went to another title: tidy up once its playback has settled.
  void titleChanged() {
    if (!Platform.isLinux) return;
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 3), () => unawaited(_trim()));
  }

  /// Playback is over. What's already waiting still runs: it's when most is free.
  void closed() => titleChanged();

  static Future<void> _trim() async {
    try {
      // Off the interface's thread: it walks through every pool.
      await Isolate.run(_mallocTrim);
    } catch (_) {
      // Not glibc: nothing to do.
    }
  }
}

void _mallocTrim() {
  DynamicLibrary.process().lookupFunction<Int Function(Size), int Function(int)>('malloc_trim')(0);
}
