import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/recent_searches.dart';

import '../support/screen_harness.dart';

const _c = TempoTokens.colors;
const _t = TempoTokens.type;
const _z = TempoTokens.size;

final _five = ['lofi beats', 'miles davis', 'Jazz', 'sigur ros', 'daft punk'];

class _Calls {
  final searched = <String>[];
  final filled = <String>[];
  int cleared = 0;
}

Widget _screen(List<String> queries, _Calls calls) => host(
  Scaffold(
    body: SingleChildScrollView(
      child: RecentSearchesList(
        queries: queries,
        onSearch: calls.searched.add,
        onFill: calls.filled.add,
        onClear: () => calls.cleared++,
      ),
    ),
  ),
);

Future<_Calls> _open(
  WidgetTester tester,
  List<String> queries, {
  double scale = 1,
}) async {
  setPhone(tester, textScale: scale);
  final calls = _Calls();
  await tester.pumpWidget(_screen(queries, calls));
  await tester.pump();
  return calls;
}

Finder _row(int i) => find.byKey(Key('recent-row-$i'));
Finder _fill(int i) => find.byKey(Key('recent-fill-$i'));

Finder _inRow(int i, Finder matching) =>
    find.descendant(of: _row(i), matching: matching);

void main() {
  setUpAll(loadBundledFonts);

  group('the look', () {
    testWidgets('a section title with an accent Clear at the right', (
      tester,
    ) async {
      await _open(tester, _five);

      final title = tester.widget<Text>(find.text('Recent searches'));
      expect(title.style!.fontSize, _t.titleMedium.fontSize);
      expect(title.style!.fontFamily, 'Space Grotesk');
      expect(title.style!.color, _c.text);
      expect(tester.getTopLeft(find.text('Recent searches')).dx, _z.gutter);

      final clear = tester.widget<Text>(find.text('Clear'));
      final accent = tester
          .element(find.byType(RecentSearchesList))
          .accent
          .color;
      expect(clear.style!.color, accent);
      expect(clear.style!.fontSize, _t.bodySmall.fontSize);
      expect(find.byKey(const Key('recent-clear')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('recent-clear')),
          matching: find.text('Clear'),
        ),
        findsOneWidget,
      );
      expect(
        tester.getTopRight(find.byKey(const Key('recent-clear'))).dx,
        lessThanOrEqualTo(360),
      );
      expect(
        tester.getCenter(find.byKey(const Key('recent-clear'))).dx,
        greaterThan(180),
      );
    });

    testWidgets('the title is a header for a screen reader', (tester) async {
      final handle = tester.ensureSemantics();
      await _open(tester, _five);
      final node = tester.getSemantics(find.text('Recent searches'));
      expect(node.getSemanticsData().flagsCollection.isHeader, isTrue);
      handle.dispose();
    });

    testWidgets('one row for each search, in the order given', (tester) async {
      await _open(tester, _five);
      for (var i = 0; i < _five.length; i++) {
        expect(_row(i), findsOneWidget);
        expect(_fill(i), findsOneWidget);
        expect(_inRow(i, find.text(_five[i])), findsOneWidget);
      }
      expect(_row(5), findsNothing);
      final tops = [for (var i = 0; i < 5; i++) tester.getTopLeft(_row(i)).dy];
      expect(tops, [...tops]..sort());
      expect(tops.toSet().length, 5);
    });

    testWidgets('a row is a history icon, 16 apart from the words', (
      tester,
    ) async {
      await _open(tester, ['lofi beats']);

      final icon = tester.widget<Icon>(
        _inRow(0, find.byIcon(Icons.history_rounded)),
      );
      expect(icon.size, 22);
      expect(icon.color, _c.textSecondary);
      expect(
        tester.getTopLeft(_inRow(0, find.byIcon(Icons.history_rounded))).dx,
        _z.gutter,
      );

      final text = tester.widget<Text>(_inRow(0, find.text('lofi beats')));
      expect(text.style!.fontSize, _t.body.fontSize);
      expect(text.style!.fontFamily, 'Inter');
      expect(text.style!.color, _c.text);
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
      expect(
        tester.getTopLeft(_inRow(0, find.text('lofi beats'))).dx,
        _z.gutter + 22 + 16,
      );
    });

    testWidgets('the arrow is 48 by 48, 22 dp, 8 from the right edge', (
      tester,
    ) async {
      await _open(tester, ['lofi beats']);

      expect(tester.getSize(_fill(0)), const Size(48, 48));
      expect(tester.getTopRight(_fill(0)).dx, 360 - 8);
      final icon = tester.widget<Icon>(
        find.descendant(
          of: _fill(0),
          matching: find.byIcon(Icons.north_west_rounded),
        ),
      );
      expect(icon.size, 22);
      expect(icon.color, _c.textSecondary);
      expect(
        tester.getCenter(_fill(0)).dy,
        closeTo(tester.getCenter(_row(0)).dy, 0.5),
      );
    });

    testWidgets('a row is at least 56 tall and spans the screen', (
      tester,
    ) async {
      await _open(tester, _five);
      for (var i = 0; i < _five.length; i++) {
        final size = tester.getSize(_row(i));
        expect(size.height, greaterThanOrEqualTo(56));
        expect(size.width, 360);
      }
      expect(tester.getSize(_row(0)).height, 56);
    });

    testWidgets('the Clear button is at least 48 tall', (tester) async {
      await _open(tester, _five);
      final size = tester.getSize(find.byKey(const Key('recent-clear')));
      expect(size.height, greaterThanOrEqualTo(_z.minTouch));
      expect(size.width, greaterThanOrEqualTo(_z.minTouch));
    });
  });

  group('what a tap does', () {
    testWidgets('Clear asks to clear, and nothing else', (tester) async {
      final calls = await _open(tester, _five);
      await tester.tap(find.byKey(const Key('recent-clear')));
      await tester.pump();
      expect(calls.cleared, 1);
      expect(calls.searched, isEmpty);
      expect(calls.filled, isEmpty);
    });

    testWidgets('the words run that search', (tester) async {
      final calls = await _open(tester, _five);
      await tester.tap(_inRow(2, find.text('Jazz')));
      await tester.pump();
      expect(calls.searched, ['Jazz']);
      expect(calls.filled, isEmpty);
      expect(calls.cleared, 0);
    });

    testWidgets('everything left of the arrow runs the search', (tester) async {
      final calls = await _open(tester, _five);
      final row = tester.getRect(_row(1));
      // The icon, the gutter and the empty space after short words.
      await tester.tapAt(Offset(row.left + 2, row.center.dy));
      await tester.tapAt(
        tester.getCenter(_inRow(1, find.byIcon(Icons.history_rounded))),
      );
      await tester.tapAt(Offset(row.right - 70, row.center.dy));
      await tester.tapAt(Offset(row.left + 100, row.top + 2));
      await tester.pump();
      expect(calls.searched, [
        'miles davis',
        'miles davis',
        'miles davis',
        'miles davis',
      ]);
      expect(calls.filled, isEmpty);
    });

    testWidgets('the arrow only puts the words back in the box', (
      tester,
    ) async {
      final calls = await _open(tester, _five);
      await tester.tap(_fill(3));
      await tester.pump();
      expect(calls.filled, ['sigur ros']);
      expect(calls.searched, isEmpty);
      expect(calls.cleared, 0);
    });

    testWidgets('each arrow sends its own row\'s words', (tester) async {
      final calls = await _open(tester, _five);
      for (var i = 0; i < _five.length; i++) {
        await tester.tap(_fill(i));
        await tester.pump();
      }
      expect(calls.filled, _five);
      expect(calls.searched, isEmpty);
    });

    testWidgets('the whole of the arrow\'s 48 dp box answers', (tester) async {
      final calls = await _open(tester, ['lofi beats']);
      final box = tester.getRect(_fill(0));
      await tester.tapAt(box.topLeft + const Offset(2, 2));
      await tester.tapAt(box.bottomRight - const Offset(2, 2));
      await tester.pump();
      expect(calls.filled, ['lofi beats', 'lofi beats']);
      expect(calls.searched, isEmpty);
    });

    testWidgets('the words go back exactly as they were given', (tester) async {
      final calls = await _open(tester, ['Miles  Davis']);
      await tester.tap(_fill(0));
      await tester.tap(_inRow(0, find.byType(Text)));
      await tester.pump();
      expect(calls.filled, ['Miles  Davis']);
      expect(calls.searched, ['Miles  Davis']);
    });
  });

  group('for a screen reader', () {
    testWidgets('a row is a button labelled with the words', (tester) async {
      final handle = tester.ensureSemantics();
      await _open(tester, _five);
      final node = tester.getSemantics(find.bySemanticsLabel('lofi beats'));
      expect(node.label, 'lofi beats');
      expect(node.getSemanticsData().flagsCollection.isButton, isTrue);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      handle.dispose();
    });

    testWidgets('the arrow says what it does', (tester) async {
      final handle = tester.ensureSemantics();
      await _open(tester, _five);
      final node = tester.getSemantics(_fill(3));
      expect(
        node.getSemanticsData().tooltip,
        'Put "sigur ros" in the search box',
      );
      expect(node.getSemanticsData().flagsCollection.isButton, isTrue);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      expect(
        find.byTooltip('Put "sigur ros" in the search box'),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('the row and its arrow are two separate nodes', (tester) async {
      final handle = tester.ensureSemantics();
      await _open(tester, ['lofi beats']);
      final row = tester.getSemantics(find.bySemanticsLabel('lofi beats'));
      expect(row.id, isNot(tester.getSemantics(_fill(0)).id));
      expect(find.bySemanticsLabel('lofi beats'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a screen reader tap on a row runs the search', (tester) async {
      final handle = tester.ensureSemantics();
      final calls = await _open(tester, _five);
      tester.semantics.tap(find.semantics.byLabel('Jazz'));
      await tester.pump();
      expect(calls.searched, ['Jazz']);
      expect(calls.filled, isEmpty);
      handle.dispose();
    });
  });

  group('nothing to show', () {
    testWidgets('an empty list draws nothing at all', (tester) async {
      await _open(tester, const []);
      expect(tester.getSize(find.byType(RecentSearchesList)), Size.zero);
      expect(find.text('Recent searches'), findsNothing);
      expect(find.text('Clear'), findsNothing);
      expect(find.byKey(const Key('recent-clear')), findsNothing);
      expect(find.byType(InkWell), findsNothing);
      expect(find.byType(IconButton), findsNothing);
    });

    testWidgets('it appears and goes away as the list does', (tester) async {
      setPhone(tester);
      final calls = _Calls();
      await tester.pumpWidget(_screen(const [], calls));
      await tester.pump();
      expect(find.text('Recent searches'), findsNothing);
      await tester.pumpWidget(_screen(['lofi'], calls));
      await tester.pump();
      expect(find.text('Recent searches'), findsOneWidget);
      expect(_row(0), findsOneWidget);
      await tester.pumpWidget(_screen(const [], calls));
      await tester.pump();
      expect(find.text('Recent searches'), findsNothing);
    });

    testWidgets('it takes no more rows than it is given', (tester) async {
      await _open(tester, ['one', 'two']);
      expect(_row(0), findsOneWidget);
      expect(_row(1), findsOneWidget);
      expect(_row(2), findsNothing);
    });
  });

  group('long and international text', () {
    final queries = {
      'a very long query': Edge.longTitle,
      'right to left': Edge.arabic,
      'hebrew': Edge.hebrew,
      'japanese': Edge.japanese,
      'emoji': Edge.emoji,
      'accents': Edge.mixed,
    };

    for (final entry in queries.entries) {
      for (final scale in [1.0, 1.3]) {
        testWidgets('${entry.key} at ${scale}x fits 360 dp wide', (
          tester,
        ) async {
          await _open(tester, [entry.value, 'short'], scale: scale);
          expect(tester.takeException(), isNull);

          for (var i = 0; i < 2; i++) {
            final row = tester.getRect(_row(i));
            expect(row.left, greaterThanOrEqualTo(0));
            expect(row.right, lessThanOrEqualTo(360));
            expect(row.height, greaterThanOrEqualTo(56));
            final arrow = tester.getRect(_fill(i));
            expect(arrow.size, const Size(48, 48));
            expect(arrow.right, 360 - 8);
            final text = tester.getRect(_inRow(i, find.byType(Text)));
            expect(text.left, greaterThanOrEqualTo(_z.gutter + 22 + 16));
            // The words stop before the arrow starts.
            expect(text.right, lessThanOrEqualTo(arrow.left));
          }
        });
      }
    }

    testWidgets('a very long query is cut with an ellipsis on one line', (
      tester,
    ) async {
      await _open(tester, [Edge.longTitle], scale: 1.3);
      final text = tester.widget<Text>(_inRow(0, find.byType(Text)));
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
      expect(tester.getSize(_row(0)).height, lessThan(80));
    });

    testWidgets('the title and Clear fit at 1.3x on a 320 dp phone', (
      tester,
    ) async {
      setPhone(tester, width: 320, textScale: 1.3);
      await tester.pumpWidget(_screen(_five, _Calls()));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byKey(const Key('recent-clear'))).height,
        greaterThanOrEqualTo(_z.minTouch),
      );
    });

    testWidgets('right to left words keep the arrow on the right', (
      tester,
    ) async {
      await _open(tester, [Edge.arabic]);
      expect(tester.getTopRight(_fill(0)).dx, 360 - 8);
      expect(tester.takeException(), isNull);
    });
  });
}
