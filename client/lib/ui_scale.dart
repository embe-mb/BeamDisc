/// Sizes the Desktop and TV interfaces to the display they're on.
///
/// TV mode is drawn for a 1080-line screen, and scaled by the display's
/// height over that, up or down. Desktop is drawn for a 900-line one, so a
/// full-screen window is well filled on any display, from 1080p to 4K. It
/// doesn't go below 100%, and in a narrow window it's no larger than leaves
/// the layouts their room. Mobile follows the phone's own scaling.
/// Settings › Interface › Size can fix the size instead.
library;

import 'dart:math';

import 'package:flutter/material.dart';

import 'settings.dart';

class UiScale extends StatelessWidget {
  const UiScale({super.key, required this.child});
  final Widget child;

  /// The interface in use, set whenever it's worked out (InterfacePrefs).
  static final mode = ValueNotifier<UiMode>(UiMode.desktop);

  /// Settings › Interface › Size: 0 for automatic, else a percentage.
  static final size = ValueNotifier<int>(0);

  /// The scale for [mode] on a display [screenHeight] logical pixels tall, in
  /// a window [windowWidth] wide.
  static double scaleFor(UiMode mode, double screenHeight, int sizePercent, {double windowWidth = double.infinity}) {
    if (mode == UiMode.mobile) return 1;
    if (sizePercent > 0) return sizePercent / 100;
    if (screenHeight <= 0) return 1;
    if (mode == UiMode.tv) return (screenHeight / 1080).clamp(0.5, 3.0);
    return min(screenHeight / 900, windowWidth / 1240).clamp(1.0, 3.0);
  }

  /// The shorter side of the display the window is on, in logical pixels
  /// (the window's own when the platform doesn't say): a 1080p screen turned
  /// on its side is still a 1080p screen.
  static double _screenHeight(BuildContext context) {
    final view = View.of(context);
    try {
      final d = view.display;
      if (d.size.shortestSide > 0 && d.devicePixelRatio > 0) return d.size.shortestSide / d.devicePixelRatio;
    } catch (_) {
      // No display information on this platform.
    }
    return view.physicalSize.height / view.devicePixelRatio;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([mode, size]),
        builder: (context, _) {
          final mq = MediaQuery.of(context);
          final s = scaleFor(mode.value, _screenHeight(context), size.value, windowWidth: mq.size.width);
          if ((s - 1).abs() < 0.01) return child;
          final logical = mq.size / s;
          return MediaQuery(
            data: mq.copyWith(
              size: logical,
              devicePixelRatio: mq.devicePixelRatio * s,
              padding: mq.padding / s,
              viewPadding: mq.viewPadding / s,
              viewInsets: mq.viewInsets / s,
              systemGestureInsets: mq.systemGestureInsets / s,
            ),
            child: FittedBox(
              fit: BoxFit.fill,
              alignment: Alignment.topLeft,
              child: SizedBox(width: logical.width, height: logical.height, child: child),
            ),
          );
        },
      );
}
