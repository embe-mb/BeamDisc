import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shows pictures or clips over the whole window, one at a time: only the
/// thing itself on a dark screen, its name above it, and a way to the next.
Future<void> showViewer(
  BuildContext context, {
  required int count,
  int at = 0,
  required String Function(int) name,
  required Widget Function(BuildContext, int) show,
  void Function(BuildContext, int)? save,
  VoidCallback? onOk,
}) =>
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close',
      barrierColor: const Color(0xFA08080A),
      transitionDuration: const Duration(milliseconds: 160),
      transitionBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
      pageBuilder: (_, __, ___) => _Viewer(count: count, at: at, name: name, show: show, save: save, onOk: onOk),
    );

class _Viewer extends StatefulWidget {
  const _Viewer({required this.count, required this.at, required this.name, required this.show, this.save, this.onOk});
  final int count, at;
  final String Function(int) name;
  final Widget Function(BuildContext, int) show;
  final void Function(BuildContext, int)? save;

  /// What OK does while the picture is chosen; closes it otherwise.
  final VoidCallback? onOk;

  @override
  State<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends State<_Viewer> {
  late int _at = widget.at;
  final _stage = FocusNode(debugLabel: 'viewer');
  final _close = FocusNode(debugLabel: 'viewer close');

  @override
  void dispose() {
    _stage.dispose();
    _close.dispose();
    super.dispose();
  }

  void _go(int by) {
    final to = _at + by;
    if (to >= 0 && to < widget.count) setState(() => _at = to);
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.pageUp) {
      _go(-1);
    } else if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.pageDown) {
      _go(1);
    } else if (k == LogicalKeyboardKey.arrowUp) {
      _close.requestFocus();
    } else if (k == LogicalKeyboardKey.arrowDown) {
      // Nothing is below it.
    } else if (e is KeyDownEvent &&
        (k == LogicalKeyboardKey.enter ||
            k == LogicalKeyboardKey.numpadEnter ||
            k == LogicalKeyboardKey.select ||
            k == LogicalKeyboardKey.space ||
            k == LogicalKeyboardKey.gameButtonA)) {
      widget.onOk != null ? widget.onOk!() : Navigator.pop(context);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// Down from the buttons is back to the picture.
  KeyEventResult _buttonKey(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent || e.logicalKey != LogicalKeyboardKey.arrowDown) return KeyEventResult.ignored;
    _stage.requestFocus();
    return KeyEventResult.handled;
  }

  Widget _side(IconData icon, String tip, int by) {
    final can = _at + by >= 0 && _at + by < widget.count;
    return ExcludeFocus(
      child: AnimatedOpacity(
        opacity: can ? 1 : 0,
        duration: const Duration(milliseconds: 120),
        child: IgnorePointer(ignoring: !can, child: _round(icon, tip, () => _go(by), size: 34)),
      ),
    );
  }

  static Widget _round(IconData icon, String tip, VoidCallback onPressed, {FocusNode? node, double size = 24}) => IconButton(
        focusNode: node,
        tooltip: tip,
        iconSize: size,
        color: Colors.white,
        style: IconButton.styleFrom(backgroundColor: Colors.white.withValues(alpha: 0.10)),
        icon: Icon(icon),
        onPressed: onPressed,
      );

  @override
  Widget build(BuildContext context) {
    final save = widget.save, many = widget.count > 1, wide = MediaQuery.sizeOf(context).width >= 700;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Focus(
        focusNode: _stage,
        autofocus: true,
        onKeyEvent: (n, e) {
          // (A Scaffold keeps Esc from the dialog it's in.)
          if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
            Navigator.pop(context);
            return KeyEventResult.handled;
          }
          return n.hasPrimaryFocus ? _key(n, e) : KeyEventResult.ignored;
        },
        child: SafeArea(
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 16, 20, 12),
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: _buttonKey,
                child: Row(spacing: 12, children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(widget.name(_at),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
                      if (many)
                        Text('${_at + 1} of ${widget.count}', style: const TextStyle(color: Colors.white60, fontSize: 13)),
                    ]),
                  ),
                  if (save != null) _round(Icons.download, 'Save', () => save(context, _at)),
                  _round(Icons.close, 'Close', () => Navigator.pop(context), node: _close),
                ]),
              ),
            ),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                // Beside the picture, a click closes it.
                onTap: () => Navigator.pop(context),
                onHorizontalDragEnd: !many
                    ? null
                    : (d) {
                        final v = d.primaryVelocity ?? 0;
                        if (v.abs() > 200) _go(v < 0 ? 1 : -1);
                      },
                child: Row(children: [
                  if (many && wide) Padding(padding: const EdgeInsets.only(left: 20), child: _side(Icons.chevron_left, 'Previous', -1)),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(wide ? 24 : 12, 4, wide ? 24 : 12, 28),
                      child: Center(
                        child: GestureDetector(onTap: widget.onOk ?? () {}, child: KeyedSubtree(key: ValueKey(_at), child: widget.show(context, _at))),
                      ),
                    ),
                  ),
                  if (many && wide) Padding(padding: const EdgeInsets.only(right: 20), child: _side(Icons.chevron_right, 'Next', 1)),
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// A picture as large as there is room for, though not more than twice its
/// size, with nothing around it.
class ViewerPicture extends StatefulWidget {
  const ViewerPicture(this.image, {super.key});
  final ImageProvider image;

  @override
  State<ViewerPicture> createState() => _ViewerPictureState();
}

class _ViewerPictureState extends State<ViewerPicture> {
  ImageStream? _stream;
  late final _listener = ImageStreamListener(
    (i, _) {
      final size = Size(i.image.width.toDouble(), i.image.height.toDouble());
      i.dispose();
      if (mounted) setState(() => _size = size);
    },
    onError: (_, __) {
      if (mounted) setState(() => _failed = true);
    },
  );
  Size? _size;
  bool _failed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_stream != null) return;
    _stream = widget.image.resolve(createLocalImageConfiguration(context))..addListener(_listener);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return const Text("This picture can't be shown", style: TextStyle(color: Colors.white70));
    final s = _size;
    if (s == null) return const CircularProgressIndicator();
    return ViewerFrame(
      size: s * 2,
      child: Image(image: widget.image, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
    );
  }
}

/// [child] in the shape of [size], no larger than it or than the room.
class ViewerFrame extends StatelessWidget {
  const ViewerFrame({super.key, required this.size, required this.child});
  final Size size;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (_, c) {
        final fit = applyBoxFit(BoxFit.scaleDown, size, c.biggest).destination;
        return SizedBox.fromSize(size: fit, child: ClipRRect(borderRadius: BorderRadius.circular(6), child: child));
      });
}
