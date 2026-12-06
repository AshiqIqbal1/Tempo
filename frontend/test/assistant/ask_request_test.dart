import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/main.dart';
import 'package:tempo/src/assistant/ask_request.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/views/assistant/chat_page.dart';
import 'package:tempo/src/views/library.dart';
import 'package:tempo/src/views/settings.dart';

import '../support/library_server.dart';
import '../support/screen_harness.dart';
import 'support.dart' show offStatus, testConsent;
import 'ui_support.dart';

const _input = Key('assistant-input');
const _prompt = 'Add more songs that fit my queue. It has Adiye coming up.';

List<TrackModel> _titled(List<String> titles) => [
  for (var i = 0; i < titles.length; i++) track(i + 1, title: titles[i]),
];

String _boxText(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(_input)).controller!.text;

ProviderContainer _containerOf(WidgetTester tester, Finder inside) =>
    ProviderScope.containerOf(tester.element(inside));

/// A page that builds its child only once [show] says so, to set the prompt
/// before the chat exists.
class _Later extends StatelessWidget {
  const _Later({required this.show, required this.child});

  final ValueNotifier<bool> show;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: show,
    builder: (context, on, _) => on ? child : const SizedBox.shrink(),
  );
}

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('queueAskPrompt', () {
    test('an empty queue asks for songs to add', () {
      expect(
        queueAskPrompt(const []),
        'Suggest some songs to add to my queue.',
      );
    });

    test('one song', () {
      expect(
        queueAskPrompt(_titled(['Adiye'])),
        'Add more songs that fit my queue. It has Adiye coming up.',
      );
    });

    test('two songs are joined with and', () {
      expect(
        queueAskPrompt(_titled(['Adiye', 'Munbe Vaa'])),
        'Add more songs that fit my queue. '
        'It has Adiye and Munbe Vaa coming up.',
      );
    });

    test('three songs: a comma, then and before the last, no Oxford comma', () {
      expect(
        queueAskPrompt(_titled(['Moongil Thottam', 'Adiye', 'Magudi Magudi'])),
        'Add more songs that fit my queue. '
        'It has Moongil Thottam, Adiye and Magudi Magudi coming up.',
      );
    });

    test('five songs name only the first three', () {
      final prompt = queueAskPrompt(
        _titled(['One', 'Two', 'Three', 'Four', 'Five']),
      );
      expect(
        prompt,
        'Add more songs that fit my queue. '
        'It has One, Two and Three coming up.',
      );
      expect(prompt, isNot(contains('Four')));
    });

    test(
      'a very long title is cut to 40 characters and the prompt stays short',
      () {
        final long = 'An Exceptionally Long Track Title ${'and going ' * 20}';
        final prompt = queueAskPrompt(_titled([long, long, long, long]));
        expect(prompt.length, lessThan(200));
        final cut = '${long.trim().substring(0, 39)}…';
        expect(cut.length, 40);
        expect(prompt, contains(cut));
        expect(prompt, isNot(contains(long.trim())));
      },
    );

    test('a title of exactly 40 characters is kept whole', () {
      final forty = 'x' * 40;
      expect(queueAskPrompt(_titled([forty])), contains(' $forty '));
      expect(queueAskPrompt(_titled([forty])), isNot(contains('…')));
    });

    test('a cut never splits an emoji', () {
      final prompt = queueAskPrompt(_titled(['\u{1F3B5}' * 50]));
      expect(prompt, contains('${'\u{1F3B5}' * 39}…'));
    });

    test('spaces and line breaks in a title become single spaces', () {
      expect(
        queueAskPrompt(_titled(['  Two\n  words '])),
        contains('It has Two words coming up.'),
      );
    });

    test('a track with a blank title is left out', () {
      TrackModel blank() => const TrackModel(
        id: 9,
        title: '  ',
        artist: 'Artist',
        album: 'Album',
        duration: 1,
      );
      expect(
        queueAskPrompt([
          blank(),
          ..._titled(['Adiye']),
        ]),
        'Add more songs that fit my queue. It has Adiye coming up.',
      );
      expect(
        queueAskPrompt([blank()]),
        'Suggest some songs to add to my queue.',
      );
    });
  });

  group('assistantAskProvider', () {
    test('holds nothing until something is asked', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(c.read(assistantAskProvider), isNull);
    });

    test('ask keeps the prompt and clear takes it away', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      c.read(assistantAskProvider.notifier).ask('Play jazz');
      expect(c.read(assistantAskProvider), 'Play jazz');
      c.read(assistantAskProvider.notifier).clear();
      expect(c.read(assistantAskProvider), isNull);
    });

    test('asking the same prompt twice tells the listeners twice', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final seen = <String?>[];
      c.listen<String?>(assistantAskProvider, (_, next) => seen.add(next));
      final ask = c.read(assistantAskProvider.notifier);
      ask.ask('Play jazz');
      ask.ask('Play jazz');
      expect(seen, ['Play jazz', 'Play jazz']);
    });
  });

  group('the chat box', () {
    late AssistantUi ui;
    setUp(() => ui = AssistantUi());
    tearDown(() => ui.dispose());

    Widget chat() => ChatPage(onUseSearch: () {});

    testWidgets('takes a prompt that was set before the chat was built', (
      tester,
    ) async {
      final show = ValueNotifier(false);
      addTearDown(show.dispose);
      await showAssistant(tester, ui, _Later(show: show, child: chat()));
      final container = _containerOf(tester, find.byType(_Later));
      container.read(assistantAskProvider.notifier).ask(_prompt);
      show.value = true;
      await tester.pump();
      await settleUi(tester);

      expect(_boxText(tester), _prompt);
      expect(container.read(assistantAskProvider), isNull);
    });

    testWidgets('takes a prompt set while the chat is open', (tester) async {
      await showAssistant(tester, ui, chat());
      expect(_boxText(tester), isEmpty);
      final container = _containerOf(tester, find.byType(ChatPage));
      container.read(assistantAskProvider.notifier).ask(_prompt);
      await tester.pump();
      await settleUi(tester);

      expect(_boxText(tester), _prompt);
      expect(container.read(assistantAskProvider), isNull);
    });

    testWidgets('puts the cursor at the end and focuses the box', (
      tester,
    ) async {
      await showAssistant(tester, ui, chat());
      _containerOf(
        tester,
        find.byType(ChatPage),
      ).read(assistantAskProvider.notifier).ask(_prompt);
      await tester.pump();
      await settleUi(tester);

      final field = tester.widget<TextField>(find.byKey(_input));
      expect(
        field.controller!.selection,
        TextSelection.collapsed(offset: _prompt.length),
      );
      expect(field.focusNode!.hasFocus, isTrue);
    });

    testWidgets('does not send it: the person presses send', (tester) async {
      await showAssistant(tester, ui, chat());
      _containerOf(
        tester,
        find.byType(ChatPage),
      ).read(assistantAskProvider.notifier).ask(_prompt);
      await tester.pump();
      await settleUi(tester);

      expect(ui.backend.requests, isEmpty);
      final send = tester.widget<IconButton>(
        find.descendant(
          of: find.byKey(const Key('assistant-send')),
          matching: find.byType(IconButton),
        ),
      );
      expect(send.onPressed, isNotNull);
    });

    testWidgets('a second prompt replaces the first', (tester) async {
      await showAssistant(tester, ui, chat());
      final container = _containerOf(tester, find.byType(ChatPage));
      container.read(assistantAskProvider.notifier).ask('First');
      await tester.pump();
      await settleUi(tester);
      container.read(assistantAskProvider.notifier).ask(_prompt);
      await tester.pump();
      await settleUi(tester);

      expect(_boxText(tester), _prompt);
    });

    testWidgets('a chat opened with no prompt waiting stays empty', (
      tester,
    ) async {
      await showAssistant(tester, ui, chat());
      expect(_boxText(tester), isEmpty);
      expect(
        _containerOf(tester, find.byType(ChatPage)).read(assistantAskProvider),
        isNull,
      );
    });
  });

  group('the shell', () {
    void shellTest(
      String name,
      Future<void> Function(WidgetTester tester, AssistantUi ui) body, {
      AssistantUi Function()? make,
    }) {
      clientTestWidgets(name, (tester) async {
        final ui = make?.call() ?? AssistantUi();
        addTearDown(ui.dispose);
        await showAssistant(
          tester,
          ui,
          const HomeScreen(),
          handler: FakeHandler(),
        );
        await settleScreen(tester);
        await body(tester, ui);
      }, respond: LibraryServer().call);
    }

    ProviderContainer shell(WidgetTester tester) =>
        _containerOf(tester, find.byType(HomeScreen));

    shellTest('a prompt opens the Ask tab with the prompt in the box', (
      tester,
      ui,
    ) async {
      expect(find.byType(ChatPage), findsNothing);
      shell(tester).read(assistantAskProvider.notifier).ask(_prompt);
      await settleScreen(tester);

      expect(find.byType(ChatPage), findsOneWidget);
      expect(find.byType(ChatPage).hitTestable(), findsOneWidget);
      expect(_boxText(tester), _prompt);
      expect(shell(tester).read(assistantAskProvider), isNull);
      expect(ui.backend.requests, isEmpty);
    });

    shellTest('from another tab, after the Ask tab was visited', (
      tester,
      ui,
    ) async {
      await tester.tap(find.byIcon(Icons.auto_awesome_outlined));
      await settleScreen(tester);
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await settleScreen(tester);
      expect(find.byType(SettingsView).hitTestable(), findsOneWidget);

      shell(tester).read(assistantAskProvider.notifier).ask(_prompt);
      await settleScreen(tester);

      expect(find.byType(ChatPage).hitTestable(), findsOneWidget);
      expect(_boxText(tester), _prompt);
      expect(shell(tester).read(assistantAskProvider), isNull);
    });

    shellTest(
      'the consent screen comes first and the prompt waits for the chat',
      (tester, ui) async {
        shell(tester).read(assistantAskProvider.notifier).ask(_prompt);
        await settleScreen(tester);

        expect(find.text(testConsent.summary!), findsOneWidget);
        expect(find.byType(ChatPage), findsNothing);
        expect(shell(tester).read(assistantAskProvider), _prompt);

        await tester.tap(find.byKey(const Key('assistant-consent-accept')));
        await settleScreen(tester);

        expect(find.byType(ChatPage), findsOneWidget);
        expect(_boxText(tester), _prompt);
        expect(shell(tester).read(assistantAskProvider), isNull);
      },
      make: () => AssistantUi(consentAccepted: false),
    );

    shellTest(
      'with no assistant, the Ask tab opens and says so, with no chat',
      (tester, ui) async {
        shell(tester).read(assistantAskProvider.notifier).ask(_prompt);
        await settleScreen(tester);

        expect(find.byType(ChatPage), findsNothing);
        expect(find.byKey(const Key('assistant-off')), findsOneWidget);
        expect(find.byType(Library).hitTestable(), findsNothing);
      },
      make: () {
        return AssistantUi(available: null)..backend.statusResult = offStatus;
      },
    );
  });
}
