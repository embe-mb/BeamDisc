import 'package:flutter/widgets.dart';

/// [pad], plus what the system's own bars and the screen's cutout cover: the
/// app draws edge to edge, so a list's last row would otherwise end beneath
/// Android's navigation buttons. (A list with no padding of its own allows
/// for them by itself; one given a padding doesn't.) The top is the app
/// bar's to handle.
EdgeInsets clearOfSystemBars(BuildContext context, EdgeInsets pad) {
  final p = MediaQuery.paddingOf(context);
  return pad + EdgeInsets.fromLTRB(p.left, 0, p.right, p.bottom);
}
