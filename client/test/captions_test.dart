import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:beamdisc/captions.dart';
import 'package:beamdisc/widgets/caption_view.dart';

/// A row as FFmpeg's decoder places it.
String at(int row, int col, String text) =>
    '{\\an7}{\\pos(${(384 * (0.1 + 0.0250 * col)).toInt()},${(288 * (0.1 + 0.0533 * row)).toInt()})}$text';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    for (final f in {for (final f in CaptionFont.values) f.family: f}.values) {
      final b = await rootBundle.load({
        'CaptionMono': 'assets/fonts/Cousine-Regular.ttf', 'CaptionMonoSerif': 'assets/fonts/CourierPrime-Regular.ttf',
        'CaptionSerif': 'assets/fonts/PTSerif-Regular.ttf', 'CaptionSans': 'assets/fonts/PTSans-Regular.ttf',
        'CaptionCasual': 'assets/fonts/ComicNeue-Bold.ttf', 'CaptionCursive': 'assets/fonts/Damion-Regular.ttf',
        'CaptionSmallCaps': 'assets/fonts/AlegreyaSansSC-Medium.ttf',
      }[f.family]!);
      await (FontLoader(f.family)..addFont(Future.value(b))).load();
    }
  });

  test('every place on the grid is read back', () {
    for (var r = 0; r < 15; r++) {
      for (var c = 0; c < 32; c++) {
        final got = parseCaptions(at(r, c, 'x')).single;
        expect((got.row, got.column, got.text), (r, c, 'x'));
      }
    }
  });

  test('colours, italics, underlining and indents', () {
    final rows = parseCaptions('${at(12, 4, r'{\i1}{\c&H00FFFF&}Yellow{\i0} plain')}\\N${at(13, 4, r'\h\h{\3c&HFF0000&}on blue')}');
    expect(rows, hasLength(2));
    expect((rows[0].runs[0].color, rows[0].runs[0].italic), (0xFFFFFF00, true));
    expect((rows[0].runs[1].text, rows[0].runs[1].italic), (' plain', false));
    expect((rows[1].column, rows[1].text, rows[1].background), (6, 'on blue', 0xFF0000FF));
    expect(parseCaptions(''), isEmpty);
    expect(parseCaptions(at(3, 0, r'\h')), isEmpty);
  });

  test('two speakers are two blocks', () {
    expect(captionBlocks(parseCaptions('${at(2, 0, 'a')}\\N${at(12, 9, 'b')}\\N${at(13, 9, 'c')}')).map((b) => b.length), [1, 2]);
  });

  test('the choices are kept', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await CaptionStyle.load(), const CaptionStyle());
    const s = CaptionStyle(
        font: CaptionFont.cursive, size: 1.5, text: CaptionColor.cyan, textOpacity: CaptionOpacity.translucent,
        edge: CaptionEdge.raised, background: CaptionColor.blue, backgroundOpacity: CaptionOpacity.none,
        window: CaptionColor.red, windowOpacity: CaptionOpacity.solid);
    await s.save();
    expect(await CaptionStyle.load(), s);
    await const CaptionStyle().save();
    expect(await CaptionStyle.load(), const CaptionStyle());
  });

  testWidgets('never off the picture or over each other, in any font at any size', (t) async {
    t.view.physicalSize = const Size(1280, 720);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    const full = 'WWWWWWWW WWWWWWWW WWWWWWWW WWWWW';
    final rows = parseCaptions([at(0, 0, full), at(1, 0, full), at(6, 20, 'Right side'), at(13, 0, full), at(14, 0, full)].join('\\N'));
    for (final picture in const [Size(640, 480), Size(1280, 720), Size(1280, 545)]) {
      for (final font in CaptionFont.values) {
        for (final size in [0.5, 1.0, 1.4, 2.0]) {
          await t.pumpWidget(Directionality(
              textDirection: TextDirection.ltr,
              child: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox.fromSize(
                      size: picture,
                      child: CaptionView(
                          rows: rows,
                          style: CaptionStyle(font: font, size: size, windowOpacity: CaptionOpacity.solid))))));
          expect(t.takeException(), isNull);
          final boxes = [for (final e in find.byType(FittedBox).evaluate()) t.getRect(find.byWidget(e.widget))];
          expect(boxes, hasLength(3));
          final why = '$picture ${font.name} $size $boxes';
          for (final b in boxes) {
            expect(b.left, greaterThanOrEqualTo(picture.width * 0.1 - 0.1), reason: why);
            expect(b.right, lessThanOrEqualTo(picture.width * 0.9 + 0.1), reason: why);
            expect(b.top, greaterThanOrEqualTo(picture.height * 0.1 - 0.1), reason: why);
            expect(b.bottom, lessThanOrEqualTo(picture.height * 0.9 + 0.1), reason: why);
          }
          expect(boxes[0].bottom, lessThanOrEqualTo(boxes[1].top + 0.1), reason: why);
          expect(boxes[1].bottom, lessThanOrEqualTo(boxes[2].top + 0.1), reason: why);
        }
      }
    }
  });
}
