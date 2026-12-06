import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/theme/appearance.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/assistant_orb.dart';
import 'package:tempo/src/views/assistant/chat_cards.dart';
import 'package:tempo/src/views/assistant/chat_messages.dart';
import 'package:tempo/src/views/assistant/reset_label.dart';

import '../assistant/support.dart';
import '../assistant/ui_support.dart';
import '../support/screen_harness.dart'
    show TestCovers, host, loadBundledFonts, setPhone;

// The thread is 328 wide on a 360 phone: 16 of gutter each side.
const _thread = 328.0;
const _left = 16.0;
const _right = _left + _thread;

ChatMessage _mine(String text) =>
    ChatMessage(id: 1, role: ChatRole.user, text: text);

ChatMessage _reply({
  String text = '',
  List<String> steps = const [],
  List<CardsBlock> cards = const [],
  List<DraftCard> drafts = const [],
  List<ActionNote> actions = const [],
  ChatError? error,
  bool finished = true,
}) => ChatMessage(
  id: 2,
  role: ChatRole.assistant,
  text: text,
  steps: steps,
  cards: cards,
  drafts: drafts,
  actions: actions,
  error: error,
  finished: finished,
);

Widget _view(
  ChatMessage message, {
  bool isLast = true,
  bool busy = false,
  VoidCallback? onRetry,
  VoidCallback? onUseSearch,
  void Function(String text)? onCommand,
}) => ChatMessageView(
  message: message,
  isLast: isLast,
  busy: busy,
  undoableId: null,
  onPlay: (_, _) {},
  onUndo: (_) {},
  onSave: (_) {},
  onDiscard: (_) {},
  onRetry: onRetry ?? () {},
  onNone: () {},
  onSearchAll: (_) {},
  onSongsLike: (_) {},
  onUseSearch: onUseSearch ?? () {},
  onCommand: onCommand ?? (_) {},
);

const _error = ChatError(
  kind: ChatErrorKind.generic,
  message: 'Something broke.',
);

void main() {
  late AssistantUi ui;
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });
  setUp(() => ui = AssistantUi());
  tearDown(() => ui.dispose());

  /// Shows [child] as the thread shows a message: inside the gutters.
  Future<void> show(
    WidgetTester tester,
    Widget child, {
    double width = 360,
    double textScale = 1.0,
    bool motion = true,
  }) async {
    setPhone(tester, width: width, textScale: textScale);
    await tester.pumpWidget(
      host(
        Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: _left),
            child: Align(
              alignment: Alignment.topCenter,
              child: SingleChildScrollView(child: child),
            ),
          ),
        ),
        appearance: MemoryAppearanceStorage(Appearance(motion: motion)),
        overrides: ui.overrides,
      ),
    );
    await settleUi(tester);
    expect(tester.takeException(), isNull);
  }

  TempoColors colors(WidgetTester tester, Finder at) =>
      tester.element(at).colors;

  group('your message', () {
    testWidgets('is a soft orange bubble on the right with a sharp corner', (
      tester,
    ) async {
      await show(tester, _view(_mine('Play something calm')));
      final bubble = find.byKey(const Key('chat-bubble-me'));
      final context = tester.element(bubble);
      final decoration =
          tester.widget<DecoratedBox>(bubble).decoration as BoxDecoration;
      expect(
        decoration.color,
        Color.alphaBlend(
          context.accent.color.withValues(alpha: 0.22),
          context.colors.surface1,
        ),
      );
      expect(
        decoration.borderRadius,
        const BorderRadius.only(
          topLeft: Radius.circular(22),
          topRight: Radius.circular(22),
          bottomLeft: Radius.circular(22),
          bottomRight: Radius.circular(6),
        ),
      );
      expect(tester.getTopRight(bubble).dx, _right);
    });

    testWidgets('has 16 and 11 of padding and medium 15/21 text', (
      tester,
    ) async {
      await show(tester, _view(_mine('Play something calm')));
      final bubble = find.byKey(const Key('chat-bubble-me'));
      final text = find.text('Play something calm');
      final box = tester.getSize(bubble);
      final words = tester.getSize(text);
      expect(box.width - words.width, 32);
      expect(box.height - words.height, 22);
      final style = tester.widget<Text>(text).style!;
      expect(style.fontFamily, 'Inter');
      expect(style.fontSize, 15);
      expect(style.fontWeight, FontWeight.w500);
      expect(style.height, closeTo(21 / 15, 0.0001));
      expect(style.color, colors(tester, text).text);
    });

    testWidgets('is at most 84 percent of the thread wide', (tester) async {
      await show(tester, _view(_mine('a long message ' * 40)));
      final width = tester.getSize(find.byKey(const Key('chat-bubble-me')));
      expect(width.width, lessThanOrEqualTo(_thread * 0.84 + 0.01));
      expect(width.width, greaterThan(_thread * 0.7));
    });

    testWidgets('leaves 8 below it', (tester) async {
      await show(tester, _view(_mine('Play something calm')));
      final gap =
          tester.getBottomLeft(find.byType(ChatMessageView)).dy -
          tester.getBottomLeft(find.byKey(const Key('chat-bubble-me'))).dy;
      expect(gap, 8);
    });

    testWidgets('an empty one draws nothing', (tester) async {
      await show(tester, _view(_mine('')));
      expect(tester.getSize(find.byType(ChatMessageView)).height, 0);
    });
  });

  group('a reply', () {
    testWidgets('is words under a small orb and the name, with no box', (
      tester,
    ) async {
      await show(tester, _view(_reply(text: 'Here are three songs.')));
      final orb = tester.widget<AssistantOrb>(find.byType(AssistantOrb));
      expect(orb.size, 20);
      final name = find.text('Tempo');
      final c = colors(tester, name);
      final nameStyle = tester.widget<Text>(name).style!;
      expect(nameStyle.fontSize, 13);
      expect(nameStyle.fontWeight, FontWeight.w600);
      expect(nameStyle.height, closeTo(18 / 13, 0.0001));
      expect(nameStyle.color, c.text.withValues(alpha: 0.8));
      // 8 between the orb and the name, 4 under the row.
      final orbBox = find.byType(AssistantOrb);
      expect(tester.getTopLeft(name).dx - tester.getTopRight(orbBox).dx, 8);
      final words = find.text('Here are three songs.');
      expect(tester.getTopLeft(words).dy - tester.getBottomLeft(orbBox).dy, 4);
      final style = tester.widget<Text>(words).style!;
      expect(style.fontFamily, 'Inter');
      expect(style.fontSize, 15);
      expect(style.fontWeight, FontWeight.w400);
      expect(style.height, closeTo(22 / 15, 0.0001));
      expect(style.color, c.text.withValues(alpha: 0.94));
      // No box: the words have no decoration around them.
      expect(
        find.ancestor(of: words, matching: find.byType(DecoratedBox)),
        findsNothing,
      );
      expect(tester.getTopLeft(words).dx, _left);
    });

    testWidgets('has words at most 94 percent of the thread wide', (
      tester,
    ) async {
      final long = 'a long answer about songs ' * 30;
      await show(tester, _view(_reply(text: long.trim())));
      final width = tester.getSize(find.text(long.trim())).width;
      expect(width, lessThanOrEqualTo(_thread * 0.94 + 0.01));
      expect(width, greaterThan(_thread * 0.8));
    });

    testWidgets('leaves 22 below it', (tester) async {
      await show(tester, _view(_reply(text: 'Here are three songs.')));
      final gap =
          tester.getBottomLeft(find.byType(ChatMessageView)).dy -
          tester.getBottomLeft(find.text('Here are three songs.')).dy;
      expect(gap, 22);
    });

    testWidgets('only the latest reply may move its orb', (tester) async {
      await show(tester, _view(_reply(text: 'Latest.')));
      expect(
        tester.widget<AssistantOrb>(find.byType(AssistantOrb)).still,
        false,
      );
      await show(tester, _view(_reply(text: 'Older.'), isLast: false));
      expect(
        tester.widget<AssistantOrb>(find.byType(AssistantOrb)).still,
        true,
      );
    });

    testWidgets('with songs only still has the orb row', (tester) async {
      await show(
        tester,
        _view(
          _reply(
            cards: [
              CardsBlock(
                kind: CardsKind.results,
                items: [card(1), card(2)],
                total: 2,
              ),
            ],
          ),
        ),
      );
      expect(find.text('Tempo'), findsOneWidget);
      expect(find.byType(AssistantOrb), findsOneWidget);
      expect(find.byType(CardsBlockView), findsOneWidget);
    });

    testWidgets('with nothing to show draws nothing', (tester) async {
      await show(tester, _view(_reply()));
      expect(tester.getSize(find.byType(ChatMessageView)).height, 0);
      expect(find.byType(AssistantOrb), findsNothing);
      expect(find.text('Tempo'), findsNothing);
    });

    testWidgets('puts its parts in the fixed order', (tester) async {
      await show(
        tester,
        _view(
          _reply(
            text: 'Here you go.',
            cards: [
              CardsBlock(kind: CardsKind.results, items: [card(1)], total: 1),
            ],
            drafts: [
              DraftCard(
                draftId: 'd1',
                name: 'Calm drive',
                tracks: [card(2)],
                count: 1,
              ),
            ],
            actions: const [
              ActionNote(actionId: 'a1', label: 'Queued a song', ok: true),
            ],
            error: _error,
          ),
        ),
      );
      double top(Finder f) => tester.getTopLeft(f).dy;
      final order = [
        top(find.text('Tempo')),
        top(find.text('Here you go.')),
        top(find.byType(CardsBlockView)),
        top(find.byKey(const Key('draft-card-d1'))),
        top(find.text('Queued a song')),
        top(find.byKey(const Key('assistant-error'))),
      ];
      expect(order, [...order]..sort());
      expect(order.toSet(), hasLength(order.length));
    });
  });

  group('while it works', () {
    final steps = ['Searched your library', 'Picked 12 songs', 'Starting up'];

    testWidgets('done steps get a check, the current step the orb', (
      tester,
    ) async {
      await show(tester, _view(_reply(finished: false, steps: steps)));
      final block = find.byKey(const Key('assistant-step'));
      expect(block, findsOneWidget);
      final checks = find.descendant(
        of: block,
        matching: find.byIcon(Icons.check_rounded),
      );
      expect(checks, findsNWidgets(2));
      final c = colors(tester, block);
      final icon = tester.widget<Icon>(checks.first);
      expect(icon.size, 18);
      expect(icon.color, c.textSecondary);
      for (final done in steps.take(2)) {
        final text = tester.widget<Text>(find.text(done));
        expect(text.style!.color, c.textSecondary);
        expect(text.maxLines, 1);
      }
      // One line each, 8 apart (an 18 high line plus the gap).
      expect(
        tester.getTopLeft(find.text(steps[1])).dy -
            tester.getTopLeft(find.text(steps[0])).dy,
        26,
      );
      final orb = tester.widget<AssistantOrb>(
        find.descendant(of: block, matching: find.byType(AssistantOrb)),
      );
      expect(orb.size, 24);
      expect(orb.mood, AssistantOrbMood.thinking);
      final current = tester.widget<Text>(find.text(steps.last));
      expect(current.style!.fontWeight, FontWeight.w600);
    });

    testWidgets('the current step shimmers when motion is on', (tester) async {
      await show(tester, _view(_reply(finished: false, steps: steps)));
      final current = find.byKey(const Key('assistant-step-current'));
      expect(
        find.descendant(of: current, matching: find.byType(ShaderMask)),
        findsOneWidget,
      );
      // It keeps moving.
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.hasRunningAnimations, isTrue);
    });

    testWidgets('the current step is still text when motion is off', (
      tester,
    ) async {
      await show(
        tester,
        _view(_reply(finished: false, steps: steps)),
        motion: false,
      );
      final current = find.byKey(const Key('assistant-step-current'));
      expect(current, findsOneWidget);
      expect(
        find.descendant(of: current, matching: find.byType(ShaderMask)),
        findsNothing,
      );
      expect(find.text(steps.last), findsOneWidget);
    });

    testWidgets('with no steps yet it says Thinking', (tester) async {
      await show(tester, _view(_reply(finished: false)));
      expect(find.byKey(const Key('assistant-step')), findsOneWidget);
      expect(find.text('Thinking'), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      expect(find.text('Tempo'), findsNothing);
    });

    testWidgets('the words and the steps share the reply', (tester) async {
      await show(
        tester,
        _view(_reply(text: 'Here are', finished: false, steps: steps)),
      );
      expect(find.text('Here are'), findsOneWidget);
      expect(find.byKey(const Key('assistant-step')), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));
      // The orb that moves is the thinking one; the name's orb waits.
      final mark = tester
          .widgetList<AssistantOrb>(find.byType(AssistantOrb))
          .firstWhere((o) => o.size == 20);
      expect(mark.still, true);
    });

    testWidgets('the steps go when the reply finishes', (tester) async {
      await show(
        tester,
        _view(_reply(text: 'Done.', steps: steps, finished: true)),
      );
      expect(find.byKey(const Key('assistant-step')), findsNothing);
      expect(find.text(steps.first), findsNothing);
      expect(find.text('Done.'), findsOneWidget);
    });

    testWidgets('a spinner is not used', (tester) async {
      await show(tester, _view(_reply(finished: false, steps: steps)));
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('long steps stay on one line at a large font', (tester) async {
      final long = 'Looking through every album and every playlist ' * 3;
      await show(
        tester,
        _view(_reply(finished: false, steps: [long, long])),
        textScale: 2.0,
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('assistant-step')), findsOneWidget);
    });
  });

  group('errors', () {
    ChatError error(
      ChatErrorKind kind, {
      String message = 'The server said so.',
      bool retryable = false,
      DateTime? resetAt,
    }) => ChatError(
      kind: kind,
      message: message,
      retryable: retryable,
      resetAt: resetAt,
    );

    Future<void> showError(
      WidgetTester tester,
      ChatError e, {
      bool isLast = true,
      bool busy = false,
      VoidCallback? onRetry,
      VoidCallback? onUseSearch,
      void Function(String)? onCommand,
      double textScale = 1.0,
    }) => show(
      tester,
      _view(
        _reply(error: e),
        isLast: isLast,
        busy: busy,
        onRetry: onRetry,
        onUseSearch: onUseSearch,
        onCommand: onCommand,
      ),
      textScale: textScale,
    );

    Finder disc() => find.byKey(const Key('assistant-error-disc'));

    testWidgets('a calm card: surface, radius 20, padding 14, a 40 disc', (
      tester,
    ) async {
      await showError(tester, error(ChatErrorKind.unavailable));
      final card = find.byKey(const Key('assistant-error'));
      final decoration =
          tester.widget<DecoratedBox>(card).decoration as BoxDecoration;
      expect(decoration.color, colors(tester, card).surface1);
      expect(decoration.borderRadius, BorderRadius.circular(20));
      expect(tester.getSize(card).width, _thread);
      expect(tester.getSize(disc()), const Size(40, 40));
      expect(
        tester.getTopLeft(disc()) - tester.getTopLeft(card),
        const Offset(14, 14),
      );
      final title = tester.widget<Text>(
        find.text("I can't reach the model right now"),
      );
      expect(title.style!.fontSize, 16);
      expect(title.style!.fontWeight, FontWeight.w600);
      final body = tester.widget<Text>(find.text('The server said so.'));
      expect(body.style!.color, colors(tester, card).textSecondary);
    });

    testWidgets('unavailable: the model cannot be reached', (tester) async {
      var searched = 0;
      await showError(
        tester,
        error(ChatErrorKind.unavailable),
        onUseSearch: () => searched++,
      );
      expect(find.text("I can't reach the model right now"), findsOneWidget);
      expect(find.text('The server said so.'), findsOneWidget);
      expect(
        find.descendant(
          of: disc(),
          matching: find.byIcon(Icons.wifi_tethering_error_rounded),
        ),
        findsOneWidget,
      );
      expect(find.text('Pause'), findsNothing);
      await tester.tap(find.text('Use search'));
      expect(searched, 1);
    });

    testWidgets('generic: it did not work, with no search button', (
      tester,
    ) async {
      await showError(
        tester,
        error(ChatErrorKind.generic, message: 'Something broke.'),
      );
      expect(find.text("That didn't work"), findsOneWidget);
      expect(find.text('Something broke.'), findsOneWidget);
      expect(
        find.descendant(
          of: disc(),
          matching: find.byIcon(Icons.wifi_tethering_error_rounded),
        ),
        findsOneWidget,
      );
      expect(find.text('Use search'), findsNothing);
    });

    testWidgets('busy: a short wait, with search', (tester) async {
      await showError(
        tester,
        error(ChatErrorKind.busy, message: 'Wait a bit.'),
      );
      expect(find.text("I'm a bit busy"), findsOneWidget);
      expect(find.text('Wait a bit.'), findsOneWidget);
      expect(
        find.descendant(
          of: disc(),
          matching: find.byIcon(Icons.hourglass_empty_rounded),
        ),
        findsOneWidget,
      );
      expect(find.text('Use search'), findsOneWidget);
    });

    testWidgets('limit: says when it is back, with Pause and Next', (
      tester,
    ) async {
      ui.now = DateTime(2030, 1, 1, 12);
      final commands = <String>[];
      var searched = 0;
      await showError(
        tester,
        error(ChatErrorKind.limit, resetAt: DateTime(2030, 1, 1, 17).toUtc()),
        onCommand: commands.add,
        onUseSearch: () => searched++,
      );
      expect(
        find.text("That's all the free answers for today"),
        findsOneWidget,
      );
      expect(
        find.text(
          "I'm back at 5:00 PM. Music, search, Pause and Next still work.",
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: disc(),
          matching: find.byIcon(Icons.hourglass_bottom_rounded),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('assistant-retry')), findsNothing);
      await tester.tap(find.text('Pause'));
      await tester.tap(find.text('Next'));
      expect(commands, ['Pause', 'Next']);
      await tester.tap(find.text('Use search'));
      expect(searched, 1);
    });

    testWidgets('limit without a time still says what works', (tester) async {
      await showError(tester, error(ChatErrorKind.limit));
      expect(
        find.text('Music, search, Pause and Next still work.'),
        findsOneWidget,
      );
    });

    testWidgets('the sentence for a limit that ends tomorrow', (tester) async {
      late BuildContext at;
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) {
              at = context;
              return const SizedBox();
            },
          ),
        ),
      );
      final now = DateTime(2030, 1, 1, 22);
      final tomorrow = DateTime(2030, 1, 2, 1).toUtc();
      expect(resetLabel(at, now, tomorrow), 'Back tomorrow at 1:00 AM.');
      expect(resetSentence(at, now, tomorrow), "I'm back tomorrow at 1:00 AM.");
    });

    testWidgets('Try again only when it can be tried, and it is the last', (
      tester,
    ) async {
      var tries = 0;
      final retryable = error(ChatErrorKind.generic, retryable: true);
      await showError(tester, retryable, onRetry: () => tries++);
      final retry = find.byKey(const Key('assistant-retry'));
      expect(retry, findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(tester.getSize(retry).height, 44);
      await tester.tap(retry);
      expect(tries, 1);

      await showError(tester, retryable, isLast: false);
      expect(retry, findsNothing);
      await showError(tester, retryable, busy: true);
      expect(retry, findsNothing);
      await showError(tester, error(ChatErrorKind.generic));
      expect(retry, findsNothing);
    });

    testWidgets('offline says nothing in the thread', (tester) async {
      await showError(
        tester,
        error(ChatErrorKind.offline, message: "You're offline."),
      );
      expect(find.text("You're offline."), findsNothing);
      expect(find.byKey(const Key('assistant-error')), findsNothing);
      expect(find.byType(AssistantOrb), findsNothing);
      expect(tester.getSize(find.byType(ChatMessageView)).height, 0);
    });

    testWidgets('offline next to words leaves just the words', (tester) async {
      await show(
        tester,
        _view(
          _reply(
            text: 'Added 7 songs.',
            error: error(ChatErrorKind.offline, message: "You're offline."),
          ),
        ),
      );
      expect(find.text('Added 7 songs.'), findsOneWidget);
      expect(find.text("You're offline."), findsNothing);
      expect(find.byKey(const Key('assistant-error')), findsNothing);
    });

    testWidgets('fit a narrow, large text phone without overflow', (
      tester,
    ) async {
      for (final kind in ChatErrorKind.values) {
        await showError(
          tester,
          error(
            kind,
            message:
                'The model service did not answer, and nothing else did '
                'either, so this is a long line.',
            retryable: true,
            resetAt: DateTime(2030, 1, 1, 17).toUtc(),
          ),
          textScale: 2.0,
        );
        expect(tester.takeException(), isNull, reason: '$kind');
      }
    });
  });

  group('command chips', () {
    testWidgets('are pills with an icon, 36 high in a 44 high tap area', (
      tester,
    ) async {
      final said = <String>[];
      await show(
        tester,
        CommandChips(
          onCommand: said.add,
          commands: const ['Pause', 'Next', 'Previous', 'Shuffle'],
        ),
      );
      final icons = {
        'Pause': Icons.pause_rounded,
        'Next': Icons.skip_next_rounded,
        'Previous': Icons.skip_previous_rounded,
        'Shuffle': Icons.shuffle_rounded,
      };
      for (final entry in icons.entries) {
        final chip = find.byKey(Key('command-chip-${entry.key}'));
        final pill = find.byKey(Key('command-chip-pill-${entry.key}'));
        expect(tester.getSize(chip).height, 44, reason: entry.key);
        expect(tester.getSize(pill).height, 36, reason: entry.key);
        expect(
          find.descendant(of: pill, matching: find.byIcon(entry.value)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: pill, matching: find.text(entry.key)),
          findsOneWidget,
        );
      }
      // They are as wide as their words, side by side, not stretched.
      final pause = find.byKey(const Key('command-chip-Pause'));
      expect(tester.getSize(pause).width, lessThan(120));
      expect(
        tester.getTopLeft(find.byKey(const Key('command-chip-Next'))).dy,
        tester.getTopLeft(pause).dy,
      );
      final pill = find.byKey(const Key('command-chip-pill-Pause'));
      final material = tester.widget<Material>(
        find.descendant(of: pill, matching: find.byType(Material)).first,
      );
      expect(material.color, colors(tester, pill).surface2);
      await tester.tap(find.text('Shuffle'));
      // A tap just above the pill, still in the 44 high area, counts.
      final above = tester.getTopLeft(
        find.byKey(const Key('command-chip-Next')),
      );
      await tester.tapAt(above + const Offset(30, 2));
      expect(said, ['Shuffle', 'Next']);
    });
  });

  group('words while dictating', () {
    Finder words() => find.byKey(const Key('live-words-text'));

    List<InlineSpan> spans(WidgetTester tester) =>
        (tester.widget<Text>(words()).textSpan! as TextSpan).children!;

    testWidgets('are a soft bubble on the right, last word in grey', (
      tester,
    ) async {
      await show(
        tester,
        const LiveWordsBubble(
          text: 'play something calm for a long dr',
          listening: true,
        ),
      );
      final bubble = find.byKey(const Key('live-words-bubble'));
      final context = tester.element(bubble);
      final decoration =
          tester.widget<DecoratedBox>(bubble).decoration as BoxDecoration;
      expect(
        decoration.color,
        Color.alphaBlend(
          context.accent.color.withValues(alpha: 0.22),
          context.colors.surface1,
        ),
      );
      expect(tester.getTopRight(bubble).dx, _right);
      final parts = spans(tester);
      final done = parts[0] as TextSpan;
      final last = parts[1] as TextSpan;
      expect(done.text, 'play something calm for a long ');
      expect(last.text, 'dr');
      expect(done.style!.color, context.colors.text);
      expect(last.style!.color, context.colors.textSecondary);
      final base = tester.widget<Text>(words()).style!;
      expect(base.fontFamily, 'Space Grotesk');
      expect(base.fontSize, 20);
      expect(base.fontWeight, FontWeight.w600);
      expect(base.height, closeTo(26 / 20, 0.0001));
    });

    testWidgets('a space at the end leaves no unfinished word', (tester) async {
      await show(
        tester,
        const LiveWordsBubble(text: 'play something ', listening: true),
      );
      final parts = spans(tester);
      expect((parts[0] as TextSpan).text, 'play something ');
      expect((parts[1] as TextSpan).text, '');
    });

    testWidgets('are at most 84 percent of the thread wide', (tester) async {
      await show(
        tester,
        LiveWordsBubble(text: 'a long thing to say ' * 20, listening: true),
      );
      final width = tester.getSize(find.byKey(const Key('live-words-bubble')));
      expect(width.width, lessThanOrEqualTo(_thread * 0.84 + 0.01));
    });

    testWidgets('show only the caret before the first word', (tester) async {
      await show(tester, const LiveWordsBubble(text: '', listening: true));
      expect(find.byKey(const Key('live-caret')), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const Key('live-caret'))),
        const Size(2, 26),
      );
      expect(
        (tester.widget<Text>(words()).textSpan! as TextSpan).children!.length,
        1,
      );
    });

    testWidgets('the caret is a thin accent bar that blinks', (tester) async {
      await show(tester, const LiveWordsBubble(text: 'play', listening: true));
      final caret = find.byKey(const Key('live-caret'));
      final accent = tester.element(caret).accent.color;
      final bar = tester.widget<ColoredBox>(
        find.descendant(of: caret, matching: find.byType(ColoredBox)),
      );
      expect(bar.color, accent);
      final seen = <double>{};
      for (var i = 0; i < 12; i++) {
        seen.add(
          tester
              .widget<Opacity>(
                find.descendant(of: caret, matching: find.byType(Opacity)),
              )
              .opacity,
        );
        await tester.pump(const Duration(milliseconds: 150));
      }
      expect(seen, {0.0, 1.0});
    });

    testWidgets('the caret stays when it is not listening or motion is off', (
      tester,
    ) async {
      Future<void> stays(Widget bubble, {bool motion = true}) async {
        await show(tester, bubble, motion: motion);
        final caret = find.byKey(const Key('live-caret'));
        for (var i = 0; i < 8; i++) {
          final opacity = find.descendant(
            of: caret,
            matching: find.byType(Opacity),
          );
          if (opacity.evaluate().isNotEmpty) {
            expect(tester.widget<Opacity>(opacity).opacity, 1);
          }
          await tester.pump(const Duration(milliseconds: 200));
        }
        expect(caret, findsOneWidget);
      }

      await stays(const LiveWordsBubble(text: 'play', listening: false));
      await stays(
        const LiveWordsBubble(text: 'play', listening: true),
        motion: false,
      );
    });

    testWidgets('fit 360 wide with a long word', (tester) async {
      await show(
        tester,
        LiveWordsBubble(text: 'play ${'x' * 60}', listening: true),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
