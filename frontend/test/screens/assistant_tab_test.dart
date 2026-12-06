import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/main.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/views/assistant/chat_page.dart';
import 'package:tempo/src/views/search.dart';
import 'package:tempo/src/widgets/full_player.dart';
import 'package:tempo/src/widgets/nav_bar.dart';

import '../assistant/support.dart' show offStatus, testConsent;
import '../assistant/ui_support.dart';
import '../support/library_server.dart';
import '../support/screen_harness.dart';

const _tabIcon = Icons.auto_awesome_outlined;

Finder get _assistantTab => find.descendant(
  of: find.byType(TempoNavBar),
  matching: find.byIcon(_tabIcon),
);

/// The app shell with the fakes in place. [server] answers the library and
/// every other plain HTTP call.
void _tabTest(
  String name,
  Future<void> Function(WidgetTester tester, AssistantUi ui) body, {
  AssistantUi Function()? make,
}) {
  clientTestWidgets(name, (tester) async {
    final ui = make?.call() ?? AssistantUi();
    addTearDown(ui.dispose);
    await body(tester, ui);
  }, respond: LibraryServer().call);
}

Future<void> _openShell(WidgetTester tester, AssistantUi ui) async {
  await showAssistant(tester, ui, const HomeScreen(), handler: FakeHandler());
  await settleScreen(tester);
}

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('whether the tab shows', () {
    _tabTest(
      'the server says 404: no tab, even if it showed before',
      (tester, ui) async {
        await _openShell(tester, ui);
        expect(_assistantTab, findsNothing);
        expect(ui.storage.readAvailable(AssistantUi.scope), isFalse);
      },
      make: () => AssistantUi(fakeBackend: false),
    );

    _tabTest('the status says it is off: no tab', (tester, ui) async {
      ui.backend.statusResult = offStatus;
      await _openShell(tester, ui);
      expect(_assistantTab, findsNothing);
    }, make: () => AssistantUi(available: null));

    _tabTest(
      'the status says it is on: the tab shows',
      (tester, ui) async {
        await _openShell(tester, ui);
        expect(_assistantTab, findsOneWidget);
      },
      make: () => AssistantUi(available: null),
    );

    _tabTest('a server that cannot be reached keeps the tab it had', (
      tester,
      ui,
    ) async {
      ui.backend.statusResult = NetworkException(
        Uri.parse('http://tempo.test'),
        Exception('down'),
      );
      await _openShell(tester, ui);
      expect(_assistantTab, findsOneWidget);
    });

    _tabTest(
      'a server that cannot be reached shows nothing it never showed',
      (tester, ui) async {
        ui.backend.statusResult = NetworkException(
          Uri.parse('http://tempo.test'),
          Exception('down'),
        );
        await _openShell(tester, ui);
        expect(_assistantTab, findsNothing);
      },
      make: () => AssistantUi(available: null),
    );

    _tabTest('the other tabs keep working with it there', (tester, ui) async {
      await _openShell(tester, ui);
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await settleScreen(tester);
      expect(find.text('Settings'), findsWidgets);
      await tester.tap(find.byIcon(Icons.search_rounded));
      await settleScreen(tester);
      expect(find.byType(SearchView), findsOneWidget);
    });

    _tabTest('switched off while it is open: back to the Library', (
      tester,
      ui,
    ) async {
      await _openShell(tester, ui);
      await tester.tap(_assistantTab);
      await settleScreen(tester);
      expect(find.byType(ChatPage), findsOneWidget);
      ui.backend.statusResult = offStatus;
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeScreen)),
      );
      await container.read(assistantAvailabilityProvider.notifier).refresh();
      await settleScreen(tester);
      expect(_assistantTab, findsNothing);
      expect(find.text('Library'), findsWidgets);
      expect(find.byType(ChatPage), findsNothing);
    });
  });

  group('Ask in the full player', () {
    Future<FakeHandler> openPlayer(WidgetTester tester, AssistantUi ui) async {
      final handler = FakeHandler()
        ..nowPlaying(
          track(7, title: 'Singappenney'),
          queue: [
            track(7, title: 'Singappenney'),
            track(8),
          ],
        );
      await showAssistant(tester, ui, const HomeScreen(), handler: handler);
      await settleScreen(tester);
      handler.markPlaying(true);
      await tester.pump();
      await tester.tap(find.byKey(const Key('mini-card')));
      await settleScreen(tester);
      expect(find.byType(FullPlayer), findsOneWidget);
      return handler;
    }

    _tabTest('closes the player and opens the Assistant tab', (
      tester,
      ui,
    ) async {
      await openPlayer(tester, ui);
      expect(find.byKey(const Key('ask-button')), findsOneWidget);
      await tester.tap(find.byKey(const Key('ask-button')));
      await settleScreen(tester);
      expect(find.byType(FullPlayer), findsNothing);
      expect(find.byType(ChatPage), findsOneWidget);
    });

    _tabTest(
      'a server without the assistant has no Ask button',
      (tester, ui) async {
        await openPlayer(tester, ui);
        expect(find.byKey(const Key('ask-button')), findsNothing);
      },
      make: () => AssistantUi(fakeBackend: false),
    );
  });

  group('the first time', () {
    _tabTest(
      'the consent screen shows the short note, once',
      (tester, ui) async {
        await _openShell(tester, ui);
        await tester.tap(_assistantTab);
        await settleScreen(tester);
        expect(find.text(testConsent.summary!), findsOneWidget);
        expect(find.text(testConsent.sentShort!), findsOneWidget);
        expect(find.text(testConsent.notSentShort!), findsOneWidget);
        expect(find.text(testConsent.warning!), findsOneWidget);
        // The full note and the lists wait behind Read the full note.
        expect(find.text(testConsent.text), findsNothing);
        expect(find.text('What you type to the assistant.'), findsNothing);
        expect(find.text('Your music files or any audio.'), findsNothing);
        expect(find.byType(ChatPage), findsNothing);
        await tester.tap(find.byKey(const Key('assistant-consent-accept')));
        await settleScreen(tester);
        expect(find.byType(ChatPage), findsOneWidget);
        expect(ui.storage.readConsent(AssistantUi.scope), testConsent.version);
        // Away and back: no second time.
        await tester.tap(find.byIcon(Icons.settings_outlined));
        await settleScreen(tester);
        await tester.tap(_assistantTab);
        await settleScreen(tester);
        expect(find.text(testConsent.summary!), findsNothing);
        expect(find.byType(ChatPage), findsOneWidget);
      },
      make: () => AssistantUi(consentAccepted: false),
    );

    _tabTest(
      'Read the full note shows the text and both lists above the buttons',
      (tester, ui) async {
        await _openShell(tester, ui);
        await tester.tap(_assistantTab);
        await settleScreen(tester);
        await tester.tap(find.byKey(const Key('assistant-consent-more')));
        await settleScreen(tester);
        expect(find.text(testConsent.text), findsOneWidget);
        expect(find.text('What you type to the assistant.'), findsOneWidget);
        expect(find.text('Your music files or any audio.'), findsOneWidget);
        expect(find.text('Hide the full note'), findsOneWidget);
        expect(
          find.byKey(const Key('assistant-consent-accept')).hitTestable(),
          findsOneWidget,
        );
        expect(ui.storage.readConsent(AssistantUi.scope), isNull);
      },
      make: () => AssistantUi(consentAccepted: false),
    );

    _tabTest(
      'Not now goes back and agrees to nothing',
      (tester, ui) async {
        await _openShell(tester, ui);
        await tester.tap(_assistantTab);
        await settleScreen(tester);
        await tester.tap(find.byKey(const Key('assistant-consent-decline')));
        await settleScreen(tester);
        expect(find.text(testConsent.summary!), findsNothing);
        expect(ui.storage.readConsent(AssistantUi.scope), isNull);
      },
      make: () => AssistantUi(consentAccepted: false),
    );

    _tabTest('an earlier yes opens the chat straight away', (tester, ui) async {
      await _openShell(tester, ui);
      await tester.tap(_assistantTab);
      await settleScreen(tester);
      expect(find.byType(ChatPage), findsOneWidget);
      expect(find.text(testConsent.summary!), findsNothing);
    });

    _tabTest('the screen comes back when the server changes its text', (
      tester,
      ui,
    ) async {
      ui.storage.writeConsent(AssistantUi.scope, 0);
      await _openShell(tester, ui);
      await tester.tap(_assistantTab);
      await settleScreen(tester);
      expect(find.text(testConsent.summary!), findsOneWidget);
    });

    _tabTest(
      'text that cannot be loaded says so and can be tried again',
      (tester, ui) async {
        ui.backend.consentResult = NetworkException(
          Uri.parse('http://tempo.test'),
          Exception('down'),
        );
        await _openShell(tester, ui);
        await tester.tap(_assistantTab);
        await settleScreen(tester);
        expect(find.byType(ChatPage), findsNothing);
        ui.backend.consentResult = testConsent;
        await tester.tap(find.byKey(const Key('assistant-consent-retry')));
        await settleScreen(tester);
        expect(find.text(testConsent.summary!), findsOneWidget);
      },
      make: () => AssistantUi(consentAccepted: false),
    );
  });

  group('in the shell', () {
    _tabTest('the chat survives a trip to another tab', (tester, ui) async {
      ui.backend.script = (_) => const [
        DeltaEvent('Hello back.'),
        DoneEvent(conversationId: 1, turns: 1),
      ];
      await _openShell(tester, ui);
      await tester.tap(_assistantTab);
      await settleScreen(tester);
      await tester.enterText(find.byKey(const Key('assistant-input')), 'hi');
      await tester.pump();
      await tester.tap(find.byKey(const Key('assistant-send')));
      await settleScreen(tester);
      await tester.tap(find.byIcon(Icons.library_music_outlined));
      await settleScreen(tester);
      await tester.tap(_assistantTab);
      await settleScreen(tester);
      expect(find.text('Hello back.'), findsOneWidget);
    });

    _tabTest('Use search takes the person to Search', (tester, ui) async {
      ui.backend.chatError = HttpStatusException(
        429,
        'Used up.',
        null,
        'quota_exhausted',
        const Duration(hours: 5),
      );
      await _openShell(tester, ui);
      await tester.tap(_assistantTab);
      await settleScreen(tester);
      await tester.enterText(find.byKey(const Key('assistant-input')), 'jazz');
      await tester.pump();
      await tester.tap(find.byKey(const Key('assistant-send')));
      await settleScreen(tester);
      await tester.tap(find.byKey(const Key('assistant-use-search')));
      await settleScreen(tester);
      expect(find.byType(SearchView), findsOneWidget);
    });
  });
}
