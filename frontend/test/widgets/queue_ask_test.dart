import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/ask_request.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/queue_ask.dart';

import '../support/screen_harness.dart';

/// An availability that never asks a server: the Ask tab shows or it does not.
class _Availability extends AssistantAvailabilityNotifier {
  _Availability(this.visible);

  final bool visible;

  @override
  AssistantAvailability build() =>
      AssistantAvailability(visible: visible, loaded: true);
}

const _card = Key('queue-ask-card');
const _button = Key('queue-ask-button');
const _openKey = Key('open-sheets');

final _tracks = [
  track(1, title: 'Moongil Thottam'),
  track(2, title: 'Adiye'),
  track(3, title: 'Magudi Magudi'),
];

Widget _app(Widget home, {bool visible = true}) => host(
  home,
  overrides: [
    assistantAvailabilityProvider.overrideWith(() => _Availability(visible)),
  ],
);

/// The card at the end of a scrolling list, as it sits in the sheet.
Widget _inList({List<Widget> before = const []}) => Scaffold(
  body: SingleChildScrollView(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...before,
        QueueAskCard(tracks: _tracks),
      ],
    ),
  ),
);

/// A first page with a button that opens two more routes over it, the last
/// one holding the card, as the player sheet and the queue sheet stack up.
class _Opener extends StatelessWidget {
  const _Opener();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: TextButton(
        key: _openKey,
        onPressed: () {
          final navigator = Navigator.of(context);
          navigator.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('player sheet')),
            ),
          );
          navigator.push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(body: QueueAskCard(tracks: _tracks)),
            ),
          );
        },
        child: const Text('Open'),
      ),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(loadBundledFonts);

  group('when the assistant is not available', () {
    testWidgets('the card draws nothing and takes no room', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(_app(_inList(), visible: false));
      await _settle(tester);

      expect(find.byKey(_card), findsNothing);
      expect(find.byKey(_button), findsNothing);
      expect(find.text('Want more like these?'), findsNothing);
      expect(tester.getSize(find.byType(QueueAskCard)).height, 0);
    });
  });

  group('when the assistant is available', () {
    testWidgets('the card says what it is for and offers Ask', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(_app(_inList()));
      await _settle(tester);

      expect(find.byKey(_card), findsOneWidget);
      expect(find.text('Want more like these?'), findsOneWidget);
      expect(find.text('Ask for songs that fit the queue'), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(_button), matching: find.text('Ask')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(_card),
          matching: find.byIcon(Icons.auto_awesome_rounded),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a gutter on both sides and 16 above, so it follows the list', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(_app(_inList()));
      await _settle(tester);

      final whole = tester.getRect(find.byType(QueueAskCard));
      final card = tester.getRect(find.byKey(_card));
      expect(card.left, whole.left + 16);
      expect(card.right, whole.right - 16);
      expect(card.top, whole.top + 16);
      expect(card.bottom, whole.bottom);
    });

    testWidgets('card fill, radius and padding follow the design', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(_app(_inList()));
      await _settle(tester);

      final decoration =
          tester.widget<DecoratedBox>(find.byKey(_card)).decoration
              as BoxDecoration;
      expect(decoration.color, TempoTokens.colors.surface2);
      expect(decoration.borderRadius, TempoTokens.radius.cardAll);

      final card = tester.getRect(find.byKey(_card));
      final icon = tester.getRect(find.byIcon(Icons.auto_awesome_rounded));
      final button = tester.getRect(find.byKey(_button));
      // 16 in from the left, 14 in from the right, 16 above and below.
      expect(icon.center.dx, card.left + 16 + 20);
      expect(button.right, card.right - 14);
      final texts = tester.getRect(
        find.descendant(of: find.byKey(_card), matching: find.byType(Column)),
      );
      expect(texts.top, greaterThanOrEqualTo(card.top + 16));
      expect(texts.bottom, lessThanOrEqualTo(card.bottom - 16));
    });

    testWidgets(
      'the icon sits in a 40 dp tinted circle, 24 dp, in the accent',
      (tester) async {
        setPhone(tester);
        await tester.pumpWidget(_app(_inList()));
        await _settle(tester);

        final accent = resolveAccent(null).color;
        final iconFinder = find.byIcon(Icons.auto_awesome_rounded);
        final icon = tester.widget<Icon>(iconFinder);
        expect(icon.size, 24);
        expect(icon.color, accent);

        final circle = find.ancestor(
          of: iconFinder,
          matching: find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).shape == BoxShape.circle,
          ),
        );
        expect(circle, findsOneWidget);
        expect(tester.getSize(circle), const Size(40, 40));
        final fill =
            (tester.widget<DecoratedBox>(circle).decoration as BoxDecoration)
                .color;
        expect(
          fill,
          Color.alphaBlend(
            accent.withValues(alpha: TempoTokens.wash.tintSoft),
            TempoTokens.colors.surface2,
          ),
        );
        // 10 dp between the circle and the words.
        expect(
          tester.getTopLeft(find.text('Want more like these?')).dx,
          tester.getRect(circle).right + 10,
        );
      },
    );

    testWidgets('the words use the title and body styles', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(_app(_inList()));
      await _settle(tester);

      final title = tester.widget<Text>(find.text('Want more like these?'));
      expect(title.style!.fontSize, TempoTokens.type.titleSmall.fontSize);
      expect(title.style!.color, TempoTokens.colors.text);
      final sub = tester.widget<Text>(
        find.text('Ask for songs that fit the queue'),
      );
      expect(sub.style!.fontSize, TempoTokens.type.bodySmall.fontSize);
      expect(sub.style!.color, TempoTokens.colors.textSecondary);
    });

    testWidgets('the Ask button is an accent pill at least 44 dp high', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(_app(_inList()));
      await _settle(tester);

      final size = tester.getSize(find.byKey(_button));
      expect(size.height, greaterThanOrEqualTo(44));
      expect(size.height, 48);
      expect(size.width, greaterThanOrEqualTo(44));

      final accent = resolveAccent(null);
      final material = tester.widget<Material>(
        find.descendant(
          of: find.byKey(_button),
          matching: find.byType(Material),
        ),
      );
      expect(material.color, accent.color);
      expect(material.shape, isA<StadiumBorder>());
      final label = tester.widget<RichText>(
        find.descendant(
          of: find.byKey(_button),
          matching: find.byType(RichText),
        ),
      );
      expect(label.text.style!.color, accent.onColor);
    });

    testWidgets('the button carries a semantics label', (tester) async {
      final handle = tester.ensureSemantics();
      setPhone(tester);
      await tester.pumpWidget(_app(_inList()));
      await _settle(tester);

      expect(
        find.bySemanticsLabel('Ask the assistant for more songs'),
        findsOneWidget,
      );
      expect(
        tester.getSemantics(find.byKey(_button)),
        matchesSemantics(
          label: 'Ask the assistant for more songs',
          isButton: true,
          isEnabled: true,
          isFocusable: true,
          hasTapAction: true,
          hasEnabledState: true,
          hasFocusAction: true,
        ),
      );
      handle.dispose();
    });

    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('lays out without overflow at text scale $scale on 360 dp', (
        tester,
      ) async {
        setPhone(tester, textScale: scale);
        await tester.pumpWidget(_app(_inList()));
        await _settle(tester);

        expect(tester.takeException(), isNull);
        final card = tester.getRect(find.byKey(_card));
        expect(card.left, 16);
        expect(card.right, 344);
        final button = tester.getRect(find.byKey(_button));
        expect(button.right, lessThanOrEqualTo(card.right));
        expect(button.left, greaterThan(card.left));
        expect(button.height, greaterThanOrEqualTo(44));
        // Nothing is pushed out of the card.
        for (final finder in [
          find.text('Want more like these?'),
          find.text('Ask for songs that fit the queue'),
          find.byIcon(Icons.auto_awesome_rounded),
        ]) {
          final r = tester.getRect(finder);
          expect(r.left, greaterThanOrEqualTo(card.left));
          expect(r.right, lessThanOrEqualTo(button.left));
        }
      });
    }

    testWidgets('both lines may wrap and the card grows with them', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(_app(_inList()));
      await _settle(tester);
      final normal = tester.getSize(find.byKey(_card)).height;

      setPhone(tester, textScale: 2.0);
      await tester.pumpWidget(_app(_inList()));
      await _settle(tester);
      expect(tester.getSize(find.byKey(_card)).height, greaterThan(normal));
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping Ask hands over the prompt and closes the sheets', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(_app(const _Opener()));
      await _settle(tester);
      await tester.tap(find.byKey(_openKey));
      await _settle(tester);
      expect(find.byKey(_card), findsOneWidget);

      final container = ProviderScope.containerOf(
        tester.element(find.byKey(_card)),
      );
      expect(container.read(assistantAskProvider), isNull);

      await tester.tap(find.byKey(_button));
      await _settle(tester);

      expect(container.read(assistantAskProvider), queueAskPrompt(_tracks));
      expect(
        container.read(assistantAskProvider),
        'Add more songs that fit my queue. '
        'It has Moongil Thottam, Adiye and Magudi Magudi coming up.',
      );
      // Both routes are gone, back on the first one.
      expect(find.byKey(_card), findsNothing);
      expect(find.text('player sheet'), findsNothing);
      expect(find.byKey(_openKey).hitTestable(), findsOneWidget);
    });
  });
}
