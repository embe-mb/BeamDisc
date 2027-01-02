import 'package:beamdisc/vcd_menu.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> select(int item, List<int?> choices,
        {int first = 1, int? prev, int? next, int? back, int? enter, int? timeout, int wait = 0, int loop = 1, List? areas}) =>
    {
      'kind': 'select', 'first': first, 'prev': prev, 'next': next, 'back': back, 'default': enter, //
      'timeout': timeout, 'wait': wait, 'loop': loop, 'item': item, 'choices': choices, if (areas != null) 'areas': areas,
    };
Map<String, dynamic> play(List<int> items, {int? prev, int? next, int? back, double time = 0, int wait = 0}) =>
    {'kind': 'play', 'prev': prev, 'next': next, 'back': back, 'time': time, 'wait': wait, 'items': items};

class Run {
  Run(Map<int, Map<String, dynamic>> lists, {int start = 0, Map<String, dynamic>? items}) {
    menu = VcdMenu(
        VcdProgram.fromJson({
          'start': start, 'seconds': 1200.0,
          'lists': {for (final e in lists.entries) '${e.key}': e.value},
          'items': items ?? {
            '2': {'at': 0.0}, '3': {'at': 30.0}, '4': {'at': 400.0}, '5': {'at': 800.0}, //
            '1000': {'still': true}, '1001': {'still': false},
          },
        }),
        play: (i) => log.add('$i'),
        replay: () => log.add('again'),
        finished: () => log.add('end'),
        position: () => at);
  }
  late final VcdMenu menu;
  final log = <String>[];
  Duration at = Duration.zero;
}

void main() {
  testWidgets('a warning, a menu, a song, and back to the menu', (t) async {
    final r = Run({
      0: play([2], next: 2),
      2: select(1000, [5, 7], prev: 0, timeout: 5, wait: 20),
      5: play([3], next: 7, back: 2),
      7: play([4], prev: 5, next: 9, back: 2),
      9: {'kind': 'end', 'item': 0},
    });
    r.menu.start();
    expect(r.menu.number(1), isFalse); // not during the warning
    r.menu.itemEnded();
    await t.pump(Duration.zero);
    expect(r.log, ['2', '1000']);
    expect(r.menu.onMenu, isTrue);
    r.menu.itemEnded(); // a still "ends" at once
    await t.pump(const Duration(seconds: 19));
    expect(r.log.last, '1000');
    expect(r.menu.number(3), isFalse);
    expect(r.menu.number(2), isTrue);
    expect((r.log.last, r.menu.onMenu, r.menu.canBack), ('4', false, true));
    await t.pump(const Duration(seconds: 30)); // the menu's own wait is over
    expect(r.log.last, '4');
    expect(r.menu.back(), isTrue);
    expect(r.log.last, '1000');
    r.menu.itemEnded();
    await t.pump(const Duration(seconds: 21)); // nobody chose
    expect(r.log.last, '3');
    r.menu.next();
    r.menu.itemEnded();
    await t.pump(Duration.zero);
    expect(r.log.last, 'end');
  });

  testWidgets('a menu that changes by itself, with hidden numbers', (t) async {
    final r = Run({
      0: select(1001, [9, null, ...List.filled(52, null), 0], enter: 9, timeout: 4),
      4: select(1001, [null, 9], enter: 9, timeout: 0, loop: 2),
      9: play([3], next: 0),
    });
    r.menu.start();
    expect((r.menu.more('5'), r.menu.more('55'), r.menu.more('1')), (true, false, false));
    r.menu.itemEnded();
    await t.pump(Duration.zero);
    expect((r.menu.number(1), r.menu.number(55)), (false, false)); // the other picture's
    r.menu.itemEnded();
    expect(r.log, ['1001', '1001', 'again']);
    expect(r.menu.enter(), isTrue);
    expect(r.log.last, '3');
  });

  test('numbers during the songs: the menu is still the menu', () {
    final r = Run({
      0: select(2, [3, 5], next: 3), // half a minute
      3: select(4, [3, 5], next: 5, back: 0),
      5: select(5, [3, 5], prev: 3, back: 0),
    });
    r.menu.start();
    expect(r.menu.onMenu, isTrue);
    expect(r.menu.number(1), isTrue);
    expect(r.menu.onMenu, isFalse);
    expect(r.menu.number(2), isTrue);
    expect(r.menu.menu(), isTrue);
    expect(r.log, ['2', '4', '5', '2']);
  });

  test('a title that takes numbers too: Menu goes to the real menu', () {
    final r = Run({
      0: select(1001, [5], next: 6, back: 6),
      6: select(1000, [5], prev: 0, back: 6),
      5: play([3], next: 0),
    });
    r.menu.start();
    r.menu.menu();
    expect(r.log, ['1001', '1000']);
    r.menu.number(1);
    r.menu.menu(); // Return leads nowhere here: the last one shown
    expect(r.log, ['1001', '1000', '3', '1000']);
  });

  test('straight to the menu during the warning', () {
    final r = Run({0: play([2], next: 1), 1: play([4], next: 2), 2: select(1000, [1])});
    r.menu.start();
    expect(r.menu.menu(), isTrue);
    expect(r.log, ['2', '1000']);
    expect(Run({0: play([2, 3])}).menu.menu(), isFalse);
  });

  testWidgets('a disc without a menu plays on and ends', (t) async {
    final r = Run({0: play([2, 77, 3], next: 6), 6: {'kind': 'end', 'item': 0}}); // no track 77
    r.menu.start();
    r.menu.itemEnded();
    r.menu.itemEnded();
    await t.pump(Duration.zero);
    expect(r.log, ['2', '3', 'end']);
  });

  test('Next and Previous within a list of films', () {
    final r = Run({0: play([2, 77, 3, 4], next: 6), 6: select(1000, [0])});
    r.menu.start();
    expect(r.menu.canPrevious, isFalse);
    r.menu.next();
    r.menu.previous();
    r.menu.next();
    r.menu.next();
    r.menu.next();
    expect(r.log, ['2', '3', '2', '3', '4', '1000']);
    expect(r.menu.program.hasMenu, isTrue);
    expect(Run({0: play([2, 3])}).menu.program.hasMenu, isFalse);
  });

  test('faulty programs stop', () {
    final round = Run({0: play([0], next: 1), 1: play([99], next: 0)})..menu.start();
    expect(round.log, ['end']);
    final nowhere = Run({0: play([0], next: 50)})..menu.start();
    expect(nowhere.log, ['end']);
  });

  testWidgets('an item played for a set time', (t) async {
    final r = Run({0: play([2, 3], time: 5)});
    r.menu.start();
    await t.pump(const Duration(milliseconds: 5100));
    expect(r.log, ['2', '3']);
    r.menu.stop();
  });

  test('a click, and "as what is playing"', () {
    final r = Run({
      0: select(1000, [2, 3], next: 3, areas: [
        [0, 0, 0, 0], [0, 0, 255, 255], [0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 51, 51], [102, 102, 153, 153], //
      ]),
      2: play([3]),
      3: play([4]),
      4: select(100, [2, 3], enter: vcdSame),
    }, items: {'3': {'at': 0.0}, '4': {'at': 9.0}, '100': {'at': 0.0}, '101': {'at': 600.0}, '1000': {'still': true}});
    r.menu.start();
    expect(r.menu.click(0.1, 0.1), isTrue);
    expect(r.log.last, '3');
    r.menu.start();
    r.menu.click(0.5, 0.5);
    expect(r.log.last, '4');
    final s = Run({
      0: select(100, [2, 3], enter: vcdSame), 2: play([3]), 3: play([4]),
    }, items: {'3': {'at': 0.0}, '4': {'at': 9.0}, '100': {'at': 0.0}, '101': {'at': 600.0}});
    s.menu.start();
    s.at = const Duration(seconds: 700);
    expect(s.menu.enter(), isTrue);
    expect(s.log.last, '4');
  });
}
