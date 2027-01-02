import 'package:beamdisc/api.dart';
import 'package:beamdisc/input/arrow_focus.dart';
import 'package:beamdisc/input/gamepad.dart';
import 'package:beamdisc/screens/settings_screen.dart';
import 'package:beamdisc/settings.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Api extends BeamDiscApi {
  _Api() : super(Uri.parse('http://127.0.0.1:1/'), null) {
    account = Account.fromJson({'id': 'a', 'name': 'a', 'admin': true});
  }
  @override
  Future<List<Library>> libraries() async => const [];
  @override
  Future<List<Account>> users() async => const [];
}

void press(LogicalKeyboardKey l, PhysicalKeyboardKey p) =>
    dispatchKeyToFocus(KeyDownEvent(physicalKey: p, logicalKey: l, timeStamp: Duration.zero));

/// Whether the focused control is, or is inside, [f].
bool focusedIn(Finder f) {
  final at = FocusManager.instance.primaryFocus?.context as Element?;
  if (at == null) return false;
  final wanted = f.evaluate().toSet();
  var found = wanted.contains(at);
  at.visitAncestorElements((e) => !(found = found || wanted.contains(e)));
  return found;
}

void main() {
  testWidgets('a gamepad gets through all the settings and back, changing none', (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final ui in [UiMode.desktop, UiMode.tv]) {
      await t.pumpWidget(MaterialApp(
          builder: (_, child) => PointerHider(child: ArrowsLeaveText(child: child!)),
          home: SettingsScreen(key: UniqueKey(), api: _Api(), ui: ui)));
      await t.pumpAndSettle();

      final groups = {for (final n in [Choices<UiMode>, Choices<bool>, Choices<NavDevice>, Choices<Deinterlace>]) n: false};
      var slider = false, text = false, last = false;
      Future<int> go(LogicalKeyboardKey l, PhysicalKeyboardKey p, bool Function() there) async {
        for (var i = 1; i <= 90; i++) {
          press(l, p);
          await t.pumpAndSettle();
          for (final g in groups.keys) {
            if (focusedIn(find.byType(g))) groups[g] = true;
          }
          // Clear of the Save bar and the top bar, whatever it lands on.
          final at = FocusManager.instance.primaryFocus!;
          if (at.context!.findAncestorWidgetOfExactType<ListView>() != null) {
            final list = t.getRect(find.byType(ListView));
            expect(at.rect.bottom, lessThanOrEqualTo(list.bottom - 16), reason: '$ui, step $i');
            expect(at.rect.top, greaterThanOrEqualTo(list.top), reason: '$ui, step $i');
          }
          slider |= focusedIn(find.byType(Slider));
          text |= focusedIn(find.byType(TextField));
          if (there()) return i;
        }
        return 0;
      }

      final down = await go(LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown,
          () => last = focusedIn(find.widgetWithText(ListTile, 'Licenses')));
      expect(last, isTrue, reason: 'stuck before the end');
      expect(down, greaterThan(20));
      // With nothing to save, that's the end.
      press(LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      expect(focusedIn(find.widgetWithText(ListTile, 'Licenses')), isTrue);
      expect(groups.values, everyElement(isTrue), reason: '$groups');
      expect((slider, text), (true, true));
      expect(find.text('No changes to save'), findsOneWidget);
      expect(
          await go(LogicalKeyboardKey.arrowUp, PhysicalKeyboardKey.arrowUp, () => focusedIn(find.byType(BackButton))),
          greaterThan(20),
          reason: 'stuck on the way back');
      expect(find.text('No changes to save'), findsOneWidget);

      // A picks.
      await go(LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown,
          () => focusedIn(find.widgetWithText(RadioListTile<UiMode>, 'Mobile')));
      press(LogicalKeyboardKey.gameButtonA, PhysicalKeyboardKey.gameButtonA);
      await t.pumpAndSettle();
      expect(find.text('Save'), findsOneWidget);
      expect(await go(LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown, () => focusedIn(find.byType(FilledButton))),
          greaterThan(0),
          reason: 'no way to Save');
    }
  });

  testWidgets('the arrows leave a text box, a keyboard\'s after going through the text', (t) async {
    final c = TextEditingController(text: 'ab');
    await t.pumpWidget(MaterialApp(
        builder: (_, child) => ArrowsLeaveText(child: child!),
        home: Scaffold(
            body: Row(children: [
          SizedBox(width: 200, child: TextField(controller: c, autofocus: true)),
          TextButton(onPressed: () {}, child: const Text('next')),
        ]))));
    await t.pumpAndSettle();
    bool out() => focusedIn(find.byType(TextButton));
    c.selection = const TextSelection.collapsed(offset: 1);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect((out(), c.selection.baseOffset), (false, 2));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(out(), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump();
    expect(focusedIn(find.byType(TextField)), isTrue);
    c.selection = const TextSelection.collapsed(offset: 0);
    Gamepad.inUse.value = true;
    press(LogicalKeyboardKey.arrowRight, PhysicalKeyboardKey.arrowRight);
    await t.pump();
    expect(out(), isTrue);
    Gamepad.inUse.value = false;
  });

  testWidgets('the pointer hides for a gamepad and comes back with the mouse', (t) async {
    var clicked = 0, lit = false;
    await t.pumpWidget(MaterialApp(
        builder: (_, child) => PointerHider(child: child!),
        home: Center(child: TextButton(onPressed: () => clicked++, onHover: (h) => lit = h, child: const Text('x')))));
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(find.text('x')));
    await t.pump();
    expect(lit, isTrue);
    MouseCursor? cursor() => RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1);
    expect(cursor(), isNot(SystemMouseCursors.none));
    Gamepad.inUse.value = true;
    await t.pump();
    await t.pump();
    expect((cursor(), lit), (SystemMouseCursors.none, false));
    await mouse.moveBy(const Offset(1, 0)); // a mouse at rest
    await t.pump();
    expect(cursor(), SystemMouseCursors.none);
    await mouse.moveBy(const Offset(8, 0));
    await t.pump();
    await t.pump();
    expect(cursor(), isNot(SystemMouseCursors.none));
    // A touch goes to what's under it.
    Gamepad.inUse.value = true;
    await t.pump();
    await t.tapAt(t.getTopLeft(find.byType(TextButton)) + const Offset(6, 12));
    await t.pump();
    expect((clicked, Gamepad.inUse.value), (1, false));
  });
}
