import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/ask_card.dart';

import '../support/screen_harness.dart';

const _card = Key('ask-card');
const _button = Key('ask-card-button');
const _badge = Key('ask-card-badge');
const _line = 'The assistant can look by mood, artist or film.';

/// The card as the Search page places it: inside the 16 dp gutter.
Widget _app(
  Widget card, {
  TextDirection direction = TextDirection.ltr,
  Color? accent,
}) => MaterialApp(
  theme: buildTempoTheme(accent: accent),
  home: Directionality(
    textDirection: direction,
    child: Scaffold(
      body: SingleChildScrollView(
        child: Padding(padding: const EdgeInsets.all(16), child: card),
      ),
    ),
  ),
);

Future<void> _show(
  WidgetTester tester, {
  String query = 'taylor swift',
  VoidCallback? onAsk,
  double textScale = 1.0,
  TextDirection direction = TextDirection.ltr,
  Color? accent,
}) async {
  setPhone(tester, textScale: textScale);
  await tester.pumpWidget(
    _app(
      AskTempoCard(query: query, onAsk: onAsk ?? () {}),
      direction: direction,
      accent: accent,
    ),
  );
}

Finder get _title => find.text('Ask Tempo to find it');

Text _textOf(WidgetTester tester, Finder f) => tester.widget<Text>(f);

void main() {
  setUpAll(() async {
    await loadBundledFonts();
  });

  group('layout', () {
    testWidgets('shows the title, the quoted query, the line and the button', (
      tester,
    ) async {
      await _show(tester);
      expect(find.byKey(_card), findsOneWidget);
      expect(_title, findsOneWidget);
      expect(find.text('"taylor swift"'), findsOneWidget);
      expect(find.text(_line), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(_button),
          matching: find.text('Ask Tempo'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(_button),
          matching: find.byIcon(Icons.auto_awesome_rounded),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the card is surface1 with the card radius', (tester) async {
      await _show(tester);
      final box = tester.widget<DecoratedBox>(find.byKey(_card));
      final decoration = box.decoration as BoxDecoration;
      expect(decoration.color, TempoTokens.colors.surface1);
      expect(decoration.borderRadius, TempoTokens.radius.cardAll);
    });

    testWidgets('the content sits 16 dp in from every edge of the card', (
      tester,
    ) async {
      await _show(tester);
      final card = tester.getRect(find.byKey(_card));
      final badge = tester.getRect(find.byKey(_badge));
      final button = tester.getRect(find.byKey(_button));
      expect(badge.left - card.left, 16);
      expect(badge.top - card.top, 16);
      expect(button.left - card.left, 16);
      expect(card.right - button.right, 16);
      expect(card.bottom - button.bottom, 16);
    });

    testWidgets('the badge is a 44 dp tile with a 24 dp accent sparkle', (
      tester,
    ) async {
      const accent = Color(0xFF3FD6D3);
      await _show(tester, accent: accent);
      expect(tester.getSize(find.byKey(_badge)), const Size(44, 44));
      final decoration =
          tester.widget<DecoratedBox>(find.byKey(_badge)).decoration
              as BoxDecoration;
      final shown = Theme.of(
        tester.element(find.byKey(_card)),
      ).extension<TempoAccentTheme>()!.accent.color;
      expect(
        decoration.color,
        shown.withValues(alpha: TempoTokens.wash.tintTile),
      );
      expect(decoration.borderRadius, TempoTokens.radius.thumbAll);
      final icon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(_badge),
          matching: find.byIcon(Icons.auto_awesome_rounded),
        ),
      );
      expect(icon.size, 24);
      expect(icon.color, shown);
    });

    testWidgets('the title and query sit 12 dp right of the badge', (
      tester,
    ) async {
      await _show(tester);
      final badge = tester.getRect(find.byKey(_badge));
      expect(tester.getRect(_title).left - badge.right, 12);
      expect(
        tester.getRect(find.text('"taylor swift"')).left - badge.right,
        12,
      );
    });

    testWidgets('the rows are 12 dp, then 16 dp apart', (tester) async {
      await _show(tester);
      final head = tester.getRect(find.byKey(_badge));
      final line = tester.getRect(find.text(_line));
      final button = tester.getRect(find.byKey(_button));
      expect(line.top - head.bottom, 12);
      expect(button.top - line.bottom, 16);
    });

    testWidgets('text uses the card title, small body and body styles', (
      tester,
    ) async {
      await _show(tester);
      final c = TempoTokens.colors;
      const t = TempoTokens.type;
      final title = _textOf(tester, _title);
      expect(title.style!.fontFamily, t.cardTitle.fontFamily);
      expect(title.style!.fontSize, t.cardTitle.fontSize);
      expect(title.style!.color, c.text);
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);

      final query = _textOf(tester, find.text('"taylor swift"'));
      expect(query.style!.fontSize, t.bodySmall.fontSize);
      expect(query.style!.color, c.textSecondary);

      final line = _textOf(tester, find.text(_line));
      expect(line.style!.fontSize, t.body.fontSize);
      expect(line.style!.color, c.textSecondary);
      expect(line.maxLines, isNull);
    });

    testWidgets('the button is accent filled, full width and 48 dp tall', (
      tester,
    ) async {
      await _show(tester, accent: const Color(0xFF3FD6D3));
      final card = tester.getRect(find.byKey(_card));
      final size = tester.getSize(find.byKey(_button));
      expect(size.height, 48);
      expect(size.width, card.width - 32);
      final filled = find.descendant(
        of: find.byKey(_button),
        matching: find.byType(FilledButton),
      );
      expect(tester.getSize(filled).height, 48);
      expect(tester.getSize(filled).width, size.width);
      final shown = Theme.of(
        tester.element(find.byKey(_card)),
      ).extension<TempoAccentTheme>()!.accent.color;
      final fill = tester.widget<Material>(
        find.descendant(of: filled, matching: find.byType(Material)).first,
      );
      expect(fill.color, shown);
    });
  });

  group('tapping', () {
    testWidgets('the button asks, once per tap', (tester) async {
      var asked = 0;
      await _show(tester, onAsk: () => asked++);
      await tester.tap(find.byKey(_button));
      expect(asked, 1);
      await tester.tap(find.byKey(_button));
      expect(asked, 2);
    });

    testWidgets('nothing else on the card asks', (tester) async {
      var asked = 0;
      await _show(tester, onAsk: () => asked++);
      await tester.tap(_title);
      await tester.tap(find.text('"taylor swift"'));
      await tester.tap(find.text(_line));
      await tester.tap(find.byKey(_badge));
      await tester.tapAt(
        tester.getTopLeft(find.byKey(_card)) + const Offset(2, 2),
      );
      expect(asked, 0);
      expect(find.byType(FilledButton), findsOneWidget);
    });

    testWidgets('the button is a labelled button', (tester) async {
      final handle = tester.ensureSemantics();
      await _show(tester);
      final node = tester.getSemantics(find.byType(FilledButton));
      expect(node.label, 'Ask Tempo');
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      handle.dispose();
    });

    testWidgets('the button is at least 48 dp each way, also at 1.3x', (
      tester,
    ) async {
      await _show(tester, textScale: 1.3);
      final size = tester.getSize(find.byKey(_button));
      expect(size.height, greaterThanOrEqualTo(48));
      expect(size.width, greaterThanOrEqualTo(48));
    });
  });

  group('hard text', () {
    testWidgets('a very long query is cut to one line with an ellipsis', (
      tester,
    ) async {
      final long = 'a long search that goes on ${'and on ' * 40}'.trim();
      await _show(tester, query: long);
      expect(tester.takeException(), isNull);
      final text = _textOf(tester, find.text('"$long"'));
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
      final card = tester.getRect(find.byKey(_card));
      expect(
        tester.getRect(find.text('"$long"')).right,
        lessThanOrEqualTo(card.right),
      );
      expect(tester.getSize(find.byKey(_badge)), const Size(44, 44));
    });

    testWidgets('a right to left query shows quoted and fits', (tester) async {
      await _show(tester, query: Edge.arabic);
      expect(tester.takeException(), isNull);
      expect(find.text('"${Edge.arabic}"'), findsOneWidget);
    });

    testWidgets('the whole card mirrors in a right to left layout', (
      tester,
    ) async {
      await _show(tester, query: Edge.hebrew, direction: TextDirection.rtl);
      expect(tester.takeException(), isNull);
      final card = tester.getRect(find.byKey(_card));
      final badge = tester.getRect(find.byKey(_badge));
      expect(card.right - badge.right, 16);
      expect(
        badge.left - tester.getRect(_title).right,
        greaterThanOrEqualTo(12),
      );
      expect(tester.getRect(find.byKey(_button)).width, card.width - 32);
    });

    testWidgets('an emoji and mixed script query fits', (tester) async {
      for (final query in [Edge.emoji, Edge.mixed, Edge.japanese]) {
        await _show(tester, query: query);
        expect(tester.takeException(), isNull);
        expect(find.text('"$query"'), findsOneWidget);
      }
    });

    testWidgets('1.3x text scale does not overflow at 360 dp wide', (
      tester,
    ) async {
      await _show(tester, textScale: 1.3, query: Edge.longTitle);
      expect(tester.takeException(), isNull);
      final card = tester.getRect(find.byKey(_card));
      expect(card.left, 16);
      expect(card.right, 344);
      for (final f in [_title, find.text(_line), find.byKey(_button)]) {
        final r = tester.getRect(f);
        expect(r.left, greaterThanOrEqualTo(card.left));
        expect(r.right, lessThanOrEqualTo(card.right));
      }
      expect(
        tester.getSize(find.byKey(_button)).height,
        greaterThanOrEqualTo(48),
      );
    });

    testWidgets('the line wraps rather than clipping at 1.3x', (tester) async {
      await _show(tester, textScale: 1.3);
      expect(tester.takeException(), isNull);
      final line = tester.getSize(find.text(_line));
      // 15 sp on a 22 sp line, scaled: one line is 28.6 dp, so two or more
      // lines are taller than that.
      expect(line.height, greaterThan(22 * 1.3));
    });

    testWidgets(
      'the head row grows with the text and the badge stays centred',
      (tester) async {
        await _show(tester, textScale: 1.3);
        final badge = tester.getRect(find.byKey(_badge));
        final title = tester.getRect(_title);
        final query = tester.getRect(find.text('"taylor swift"'));
        expect(badge.size, const Size(44, 44));
        expect(query.bottom - title.top, greaterThan(44));
        expect(badge.center.dy, closeTo((title.top + query.bottom) / 2, 0.5));
      },
    );
  });
}
