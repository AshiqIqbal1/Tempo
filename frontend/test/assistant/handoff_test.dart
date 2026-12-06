import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/handoff.dart';
import 'package:tempo/src/views/assistant/assistant_page.dart';
import 'package:tempo/src/views/assistant/chat_page.dart';
import 'package:tempo/src/widgets/cover.dart' show CoverImages;

import '../support/screen_harness.dart' show TestCovers, loadBundledFonts;
import 'ui_support.dart';

/// Shows [child] while [shown] is true, and nothing otherwise, so a test can
/// hold a prompt before the widget exists and take the widget away again.
/// [rebuilds] makes it build again without changing anything.
class _Toggle extends StatefulWidget {
  const _Toggle({required this.shown, required this.child, this.rebuilds});

  final ValueNotifier<bool> shown;
  final ValueNotifier<int>? rebuilds;
  final Widget child;

  @override
  State<_Toggle> createState() => _ToggleState();
}

class _ToggleState extends State<_Toggle> {
  @override
  void initState() {
    super.initState();
    widget.shown.addListener(_changed);
    widget.rebuilds?.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    widget.shown.removeListener(_changed);
    widget.rebuilds?.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.shown.value ? widget.child : const SizedBox();
}

List<AssistantEvent> _reply(String text) => [
  DeltaEvent(text),
  const DoneEvent(conversationId: 1, turns: 1),
];

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(CoverImages)));

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  group('the held prompt', () {
    test('starts empty', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(c.read(assistantHandoffProvider), isNull);
      expect(c.read(assistantHandoffProvider.notifier).take(), isNull);
    });

    test('ask holds the text, trimmed', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      c.read(assistantHandoffProvider.notifier).ask('  taylor swift \n');
      expect(c.read(assistantHandoffProvider), 'taylor swift');
    });

    test('a blank ask is ignored and keeps what was held', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final handoff = c.read(assistantHandoffProvider.notifier);
      handoff.ask('');
      handoff.ask('   ');
      handoff.ask('\n\t');
      expect(c.read(assistantHandoffProvider), isNull);
      handoff.ask('jazz');
      handoff.ask('  ');
      expect(c.read(assistantHandoffProvider), 'jazz');
    });

    test('a later ask replaces the earlier one', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final handoff = c.read(assistantHandoffProvider.notifier);
      handoff.ask('first');
      handoff.ask('second');
      expect(handoff.take(), 'second');
      expect(handoff.take(), isNull);
    });

    test('take hands the text over once and clears it', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final handoff = c.read(assistantHandoffProvider.notifier);
      handoff.ask('rain songs');
      expect(handoff.take(), 'rain songs');
      expect(c.read(assistantHandoffProvider), isNull);
      expect(handoff.take(), isNull);
    });

    test('the same words can be asked again after they were taken', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final seen = <String?>[];
      c.listen(assistantHandoffProvider, (_, next) => seen.add(next));
      final handoff = c.read(assistantHandoffProvider.notifier);
      handoff.ask('jazz');
      handoff.take();
      handoff.ask('jazz');
      expect(seen, ['jazz', null, 'jazz']);
    });
  });

  group('AskHandoff', () {
    late AssistantUi ui;
    setUp(() {
      ui = AssistantUi();
      ui.backend.script = (_) => _reply('On it.');
    });
    tearDown(() => ui.dispose());

    Future<ValueNotifier<bool>> open(
      WidgetTester tester, {
      bool shown = true,
      ValueNotifier<int>? rebuilds,
    }) async {
      final notifier = ValueNotifier<bool>(shown);
      addTearDown(notifier.dispose);
      await showAssistant(
        tester,
        ui,
        _Toggle(
          shown: notifier,
          rebuilds: rebuilds,
          child: AskHandoff(child: ChatPage(onUseSearch: () {})),
        ),
      );
      return notifier;
    }

    testWidgets('does nothing when nothing is pending', (tester) async {
      await open(tester);
      await settleUi(tester);
      expect(ui.backend.requests, isEmpty);
      expect(_container(tester).read(chatControllerProvider).messages, isEmpty);
    });

    testWidgets('a prompt held before it is built is sent once it is', (
      tester,
    ) async {
      final shown = await open(tester, shown: false);
      _container(tester).read(assistantHandoffProvider.notifier).ask('jazz');
      await settleUi(tester);
      expect(ui.backend.requests, isEmpty);
      expect(_container(tester).read(assistantHandoffProvider), 'jazz');

      shown.value = true;
      await settleUi(tester);
      expect(ui.backend.requests.map((r) => r.message), ['jazz']);
      expect(_container(tester).read(assistantHandoffProvider), isNull);
      expect(find.text('jazz'), findsOneWidget);
      expect(find.text('On it.'), findsOneWidget);
    });

    testWidgets('a prompt that arrives while it is on screen is sent', (
      tester,
    ) async {
      await open(tester);
      _container(
        tester,
      ).read(assistantHandoffProvider.notifier).ask(' taylor swift ');
      await settleUi(tester);
      expect(ui.backend.requests.map((r) => r.message), ['taylor swift']);
      expect(_container(tester).read(assistantHandoffProvider), isNull);
      expect(find.text('taylor swift'), findsOneWidget);
    });

    testWidgets('one ask is one message, however often it rebuilds', (
      tester,
    ) async {
      final rebuilds = ValueNotifier<int>(0);
      addTearDown(rebuilds.dispose);
      await open(tester, rebuilds: rebuilds);
      _container(tester).read(assistantHandoffProvider.notifier).ask('jazz');
      for (var i = 0; i < 4; i++) {
        rebuilds.value++;
        await settleUi(tester);
      }
      expect(ui.backend.requests, hasLength(1));
      expect(find.text('jazz'), findsOneWidget);
    });

    testWidgets('a second ask after the first was sent is sent too', (
      tester,
    ) async {
      await open(tester);
      final handoff = _container(
        tester,
      ).read(assistantHandoffProvider.notifier);
      handoff.ask('jazz');
      await settleUi(tester);
      handoff.ask('rock');
      await settleUi(tester);
      expect(ui.backend.requests.map((r) => r.message), ['jazz', 'rock']);
    });

    testWidgets('a blank ask sends nothing', (tester) async {
      await open(tester);
      _container(tester).read(assistantHandoffProvider.notifier).ask('   ');
      await settleUi(tester);
      expect(ui.backend.requests, isEmpty);
    });

    testWidgets('only the latest of two held prompts is sent', (tester) async {
      final shown = await open(tester, shown: false);
      final handoff = _container(
        tester,
      ).read(assistantHandoffProvider.notifier);
      handoff.ask('first');
      handoff.ask('second');
      shown.value = true;
      await settleUi(tester);
      expect(ui.backend.requests.map((r) => r.message), ['second']);
    });

    testWidgets('once it is gone it sends nothing and the prompt is kept', (
      tester,
    ) async {
      final shown = await open(tester);
      shown.value = false;
      await settleUi(tester);
      _container(tester).read(assistantHandoffProvider.notifier).ask('jazz');
      await settleUi(tester);
      expect(ui.backend.requests, isEmpty);
      expect(_container(tester).read(assistantHandoffProvider), 'jazz');
      // And it is not lost: the next time it shows, it goes.
      shown.value = true;
      await settleUi(tester);
      expect(ui.backend.requests.map((r) => r.message), ['jazz']);
    });

    testWidgets('a reply that is still coming holds the prompt back', (
      tester,
    ) async {
      ui.backend.script = null;
      await open(tester);
      final chat = _container(tester).read(chatControllerProvider.notifier);
      chat.send('first question');
      await settleUi(tester);
      expect(_container(tester).read(chatControllerProvider).busy, isTrue);

      _container(tester).read(assistantHandoffProvider.notifier).ask('jazz');
      await settleUi(tester);
      expect(ui.backend.requests.map((r) => r.message), ['first question']);
      expect(_container(tester).read(assistantHandoffProvider), 'jazz');

      ui.backend.last
        ..emit(const DeltaEvent('Done.'))
        ..emit(const DoneEvent(conversationId: 1, turns: 1));
      await ui.backend.last.finish();
      await settleUi(tester);
      expect(ui.backend.requests.map((r) => r.message), [
        'first question',
        'jazz',
      ]);
      expect(_container(tester).read(assistantHandoffProvider), isNull);
    });
  });

  group('on the Assistant tab', () {
    late AssistantUi ui;
    tearDown(() => ui.dispose());

    Future<ValueNotifier<bool>> openTab(
      WidgetTester tester, {
      required bool accepted,
      bool shown = true,
    }) async {
      ui = AssistantUi(consentAccepted: accepted);
      ui.backend.script = (_) => _reply('Looking.');
      final notifier = ValueNotifier<bool>(shown);
      addTearDown(notifier.dispose);
      await showAssistant(
        tester,
        ui,
        _Toggle(
          shown: notifier,
          child: AssistantPage(onUseSearch: () {}, onLeave: () {}),
        ),
      );
      return notifier;
    }

    testWidgets('a prompt held before the tab opens is sent once the chat '
        'shows', (tester) async {
      final shown = await openTab(tester, accepted: true, shown: false);
      _container(tester).read(assistantHandoffProvider.notifier).ask('moody');
      shown.value = true;
      await settleUi(tester);
      expect(find.byType(ChatPage), findsOneWidget);
      expect(ui.backend.requests.map((r) => r.message), ['moody']);
      expect(find.text('moody'), findsOneWidget);
      expect(find.text('Looking.'), findsOneWidget);
    });

    testWidgets('the consent screen keeps the prompt until it is accepted', (
      tester,
    ) async {
      final shown = await openTab(tester, accepted: false, shown: false);
      _container(
        tester,
      ).read(assistantHandoffProvider.notifier).ask('taylor swift');
      shown.value = true;
      await settleUi(tester);
      expect(find.byType(ChatPage), findsNothing);
      expect(ui.backend.requests, isEmpty);
      expect(_container(tester).read(assistantHandoffProvider), 'taylor swift');

      await tester.tap(find.byKey(const Key('assistant-consent-accept')));
      await settleUi(tester);
      expect(find.byType(ChatPage), findsOneWidget);
      expect(ui.backend.requests.map((r) => r.message), ['taylor swift']);
      expect(find.text('taylor swift'), findsOneWidget);
      expect(_container(tester).read(assistantHandoffProvider), isNull);
    });

    testWidgets('a prompt that arrives while the consent screen shows waits '
        'for it too', (tester) async {
      await openTab(tester, accepted: false);
      expect(find.byType(ChatPage), findsNothing);
      _container(tester).read(assistantHandoffProvider.notifier).ask('rain');
      await settleUi(tester);
      expect(ui.backend.requests, isEmpty);
      await tester.tap(find.byKey(const Key('assistant-consent-accept')));
      await settleUi(tester);
      expect(ui.backend.requests.map((r) => r.message), ['rain']);
    });

    testWidgets('declining consent sends nothing', (tester) async {
      await openTab(tester, accepted: false);
      _container(tester).read(assistantHandoffProvider.notifier).ask('rain');
      await tester.tap(find.byKey(const Key('assistant-consent-decline')));
      await settleUi(tester);
      expect(ui.backend.requests, isEmpty);
      expect(ui.storage.readConsent(AssistantUi.scope), isNull);
    });
  });
}
