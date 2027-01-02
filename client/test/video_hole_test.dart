import 'package:beamdisc/widgets/video_hole.dart';
import 'package:beamdisc/window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the window under the app is told where the picture goes, when it changes', (t) async {
    final calls = <MethodCall>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('beamdisc/window'), (c) async {
      calls.add(c);
      return null;
    });
    t.view
      ..devicePixelRatio = 1.5
      ..physicalSize = const Size(1200, 900);
    addTearDown(t.view.reset);
    Widget at(double top) => Directionality(
        textDirection: TextDirection.ltr,
        child: Padding(padding: EdgeInsets.only(top: top), child: const VideoHole()));
    await t.pumpWidget(at(0));
    await t.pump();
    expect(calls.single.arguments, [0, 0, 1200, 900, 1]);
    await t.pumpWidget(at(0));
    expect(calls, hasLength(1));
    await t.pumpWidget(at(40));
    await t.pump();
    expect(calls.last.arguments, [0, 60, 1200, 840, 2]);
    expect(AppWindow.videoUnder, isFalse);
  });
}
