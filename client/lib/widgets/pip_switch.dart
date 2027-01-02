import 'package:flutter/material.dart';

/// "x0,y0,x1,y1" as the player gives a place in the picture.
Rect? boxOf(String? s) {
  final v = [for (final n in (s ?? '').split(',')) double.tryParse(n)];
  return v.length == 4 && !v.contains(null) ? Rect.fromLTRB(v[0]!, v[1]!, v[2]!, v[3]!) : null;
}

/// When a film's picture-in-picture is worth pointing out: where it has
/// something, but not at every part of a film that has dozens, and no more
/// once it was tried or turned off.
class PipOffers {
  bool enabled = false;
  bool _done = false;
  int _offers = 0;
  Duration? _last;

  static const most = 3;
  static const between = Duration(minutes: 10);

  /// Whether to offer it now, at [at] in the film (then counted as done).
  bool offer(Duration at) {
    final last = _last;
    if (!enabled || _done || _offers >= most || (last != null && (at - last).abs() < between)) return false;
    _last = at;
    _offers++;
    return true;
  }

  void accepted() => _done = true;
  void declined() => _done = true;
}

/// The button that offers it, in the Skip button's style and place.
class PipOffer extends StatelessWidget {
  const PipOffer({super.key, required this.shown, required this.onPressed, this.scale = 1, this.hint});

  final bool shown;
  final VoidCallback onPressed;
  final double scale;

  /// The key or button for it.
  final String? hint;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: const Duration(milliseconds: 400),
        child: IgnorePointer(
          ignoring: !shown,
          child: ExcludeSemantics(
            excluding: !shown,
            child: Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8 * scale),
              child: InkWell(
                canRequestFocus: false,
                borderRadius: BorderRadius.circular(8 * scale),
                onTap: onPressed,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 18 * scale, vertical: 12 * scale),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.picture_in_picture, size: 21 * scale, color: Colors.black),
                    SizedBox(width: 9 * scale),
                    Text('Watch picture-in-picture',
                        style: TextStyle(color: Colors.black, fontSize: 16 * scale, fontWeight: FontWeight.w600)),
                    if (hint != null) ...[
                      SizedBox(width: 9 * scale),
                      Text(hint!, style: TextStyle(color: Colors.black54, fontSize: 14 * scale, fontWeight: FontWeight.w600)),
                    ],
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
}

/// The switch for a Blu-ray's picture-in-picture, for a phone or (dense) a
/// desktop's toolbar: named where there's room, and filled while it's on.
class PipSwitch extends StatelessWidget {
  const PipSwitch({super.key, required this.on, required this.onPressed, this.dense = false, this.named = true, this.tip});

  final bool on;
  final VoidCallback onPressed;
  final bool dense;
  final bool named;
  final String? tip;

  /// About how wide the dense switch is with its name.
  static const double denseWidth = 170;

  @override
  Widget build(BuildContext context) {
    final ink = on ? Colors.black : Colors.white;
    final icon = Icon(on ? Icons.picture_in_picture : Icons.picture_in_picture_outlined, size: dense ? 18 : 20, color: ink);
    final button = Semantics(
      toggled: on,
      label: named ? null : 'Picture-in-picture',
      child: TextButton(
        style: TextButton.styleFrom(
          minimumSize: dense ? const Size(36, 28) : const Size(48, 40),
          tapTargetSize: dense ? MaterialTapTargetSize.shrinkWrap : MaterialTapTargetSize.padded,
          padding: EdgeInsets.symmetric(horizontal: dense ? 10 : 14),
          foregroundColor: ink,
          backgroundColor: on ? Colors.white : (dense ? Colors.white12 : Colors.white24),
          shape: const StadiumBorder(),
          textStyle: TextStyle(fontSize: dense ? 12 : 14, fontWeight: FontWeight.w600),
        ),
        onPressed: onPressed,
        child: named
            ? Row(mainAxisSize: MainAxisSize.min, children: [
                icon,
                const SizedBox(width: 8),
                const Flexible(child: Text('Picture-in-picture', maxLines: 1, overflow: TextOverflow.ellipsis)),
              ])
            : icon,
      ),
    );
    return tip == null ? button : Tooltip(message: tip, child: button);
  }
}

/// What turning it on says, at the top of the picture, clear of the controls
/// and of where discs put the small video. (That comes and goes, and with
/// nothing on screen it can look as if nothing happened.)
class PipNote extends StatelessWidget {
  const PipNote({super.key, required this.shown, this.big = false});

  final bool shown;
  final bool big;

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: AnimatedOpacity(
              opacity: shown ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: Container(
                margin: const EdgeInsets.fromLTRB(20, 96, 20, 0),
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                decoration: BoxDecoration(color: const Color(0xCC000000), borderRadius: BorderRadius.circular(22)),
                child: Text(
                  'Picture-in-picture on. It appears when the disc has something to show.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white, fontSize: big ? 20 : 14, fontWeight: FontWeight.w500),
                ),
              ),
            ),
          ),
        ),
      );
}
