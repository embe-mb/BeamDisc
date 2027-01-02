import 'package:beamdisc/system_insets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a list ends above the navigation buttons', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(size: Size(800, 600), padding: EdgeInsets.only(top: 24, bottom: 48)),
        child: Scaffold(
          appBar: AppBar(),
          body: Builder(
            builder: (context) => ListView(
              padding: clearOfSystemBars(context, const EdgeInsets.all(16)),
              children: [for (var i = 0; i < 40; i++) SizedBox(height: 50, child: Text('row $i'))],
            ),
          ),
        ),
      ),
    ));
    await tester.drag(find.byType(ListView), const Offset(0, -5000));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(SizedBox).last).bottom, 600 - 48 - 16);
  });
}
