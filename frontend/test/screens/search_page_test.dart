import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/main.dart';
import 'package:tempo/src/assistant/handoff.dart';
import 'package:tempo/src/data/recent_searches.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_page.dart';
import 'package:tempo/src/views/assistant/voice_page.dart';
import 'package:tempo/src/views/search.dart';
import 'package:tempo/src/widgets/ask_card.dart';
import 'package:tempo/src/widgets/nav_bar.dart';
import 'package:tempo/src/widgets/recent_searches.dart';
import 'package:tempo/src/widgets/state_view.dart';
import 'package:tempo/src/widgets/top_result_card.dart';
import 'package:tempo/src/widgets/track_row.dart';

import '../assistant/support.dart' show offStatus;
import '../assistant/ui_support.dart';
import '../support/library_server.dart';
import '../support/screen_harness.dart';

const _z = TempoTokens.size;

/// What the page keeps its searches under in these tests.
const _scope = '$testServer|';

/// An assistant the server says is switched off, so there is no Ask tab.
AssistantUi _assistantOff() =>
    AssistantUi(available: false)..backend.statusResult = offStatus;

/// The Search page as the owner settled it: the microphone, Recent searches,
/// the Top result card and the Ask card, on the Deeper wash.
class _Server {
  List<Map<String, dynamic>> found = manyTracks(4);
  final searches = <String>[];

  Future<http.Response> call(http.Request req) async {
    if (req.url.path == '/tracks/search') {
      searches.add(req.url.queryParameters['q']!);
      return jsonResponse(found);
    }
    return jsonResponse(<Object>[]);
  }
}

void _pageTest(
  String name,
  Future<void> Function(
    WidgetTester tester,
    _Server server,
    AssistantUi ui,
    MemoryRecentSearchesStore recent,
  )
  body, {
  AssistantUi Function()? make,
  List<String> recents = const [],
}) {
  testWidgets(name, (tester) {
    final server = _Server();
    final ui = make?.call() ?? AssistantUi();
    addTearDown(ui.dispose);
    final store = MemoryRecentSearchesStore();
    if (recents.isNotEmpty) store.write(_scope, recents);
    store.writes = 0;
    return http.runWithClient(
      () => body(tester, server, ui, store),
      () => MockClient((req) => server.call(req)),
    );
  });
}

Future<void> _open(
  WidgetTester tester,
  AssistantUi ui,
  MemoryRecentSearchesStore recent, {
  FakeHandler? handler,
  VoidCallback? onAsk,
  double scale = 1,
}) async {
  setPhone(tester, textScale: scale);
  await tester.pumpWidget(
    host(
      Scaffold(body: SearchView(onAsk: onAsk)),
      handler: handler ?? FakeHandler(),
      overrides: [
        ...ui.overrides,
        recentSearchesStoreProvider.overrideWithValue(recent),
      ],
    ),
  );
  await settleUi(tester);
}

Future<void> _type(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField), query);
  await tester.pump(const Duration(milliseconds: 200));
  await settleScreen(tester);
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(SearchView)));

String _fieldText(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).controller!.text;

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('the field and its microphone', () {
    _pageTest('there is no microphone when the assistant is off', (
      tester,
      server,
      ui,
      recent,
    ) async {
      await _open(tester, ui, recent);
      expect(find.byTooltip('Voice command'), findsNothing);
      await _type(tester, 'night');
      expect(find.byTooltip('Voice command'), findsNothing);
      expect(find.byTooltip('Clear'), findsOneWidget);
    }, make: _assistantOff);

    _pageTest('the microphone sits at the right of the white pill', (
      tester,
      server,
      ui,
      recent,
    ) async {
      await _open(tester, ui, recent);
      final mic = find.byTooltip('Voice command');
      expect(mic, findsOneWidget);
      expect(find.byTooltip('Clear'), findsNothing);
      final size = tester.getSize(mic);
      expect(size.width, greaterThanOrEqualTo(_z.minTouch));
      expect(size.height, greaterThanOrEqualTo(_z.minTouch));
      final field = tester.getRect(find.byType(TextField));
      expect(tester.getRect(mic).right, lessThanOrEqualTo(field.right));
      expect(tester.getRect(mic).right, greaterThan(field.right - 16));
      final icon = tester.widget<Icon>(
        find.descendant(of: mic, matching: find.byIcon(Icons.mic_rounded)),
      );
      expect(icon.color, TempoTokens.colors.onInverseSurface);
    });

    _pageTest('once you type, the clear X sits just before the microphone', (
      tester,
      server,
      ui,
      recent,
    ) async {
      await _open(tester, ui, recent);
      await _type(tester, 'night');
      final clear = tester.getRect(find.byTooltip('Clear'));
      final mic = tester.getRect(find.byTooltip('Voice command'));
      expect(clear.right, lessThanOrEqualTo(mic.left));
      expect(mic.left - clear.right, lessThan(8));
      expect(clear.width, greaterThanOrEqualTo(_z.minTouch));
      expect(mic.width, greaterThanOrEqualTo(_z.minTouch));
      // The field is still one 56 dp pill.
      expect(tester.getSize(find.byType(TextField)).height, _z.fieldHeight);
    });

    _pageTest('the microphone opens voice mode once the person has agreed', (
      tester,
      server,
      ui,
      recent,
    ) async {
      var asked = 0;
      await _open(tester, ui, recent, onAsk: () => asked++);
      await tester.tap(find.byTooltip('Voice command'));
      await settleUi(tester);
      expect(find.byType(VoicePage), findsOneWidget);
      expect(asked, 0);
    });

    _pageTest(
      'before the person has agreed, the microphone opens the Assistant tab',
      (tester, server, ui, recent) async {
        var asked = 0;
        await _open(tester, ui, recent, onAsk: () => asked++);
        await tester.tap(find.byTooltip('Voice command'));
        await settleUi(tester);
        expect(find.byType(VoicePage), findsNothing);
        expect(asked, 1);
        // Nothing is sent to the assistant from here.
        expect(ui.backend.requests, isEmpty);
      },
      make: () => AssistantUi(consentAccepted: false),
    );

    _pageTest('the page and its microphone fit at 1.3x text', (
      tester,
      server,
      ui,
      recent,
    ) async {
      await _open(tester, ui, recent, scale: 1.3);
      await _type(tester, 'a long search ${Edge.arabic} ${Edge.japanese}');
      expect(tester.takeException(), isNull);
    });
  });

  group('before you type: recent searches', () {
    _pageTest(
      'the last searches show under the box, newest first',
      (tester, server, ui, recent) async {
        await _open(tester, ui, recent);
        expect(find.byType(RecentSearchesList), findsOneWidget);
        expect(find.text('Recent searches'), findsOneWidget);
        expect(find.text('kadhal'), findsOneWidget);
        expect(find.text('rain songs'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('kadhal')).dy,
          lessThan(tester.getTopLeft(find.text('rain songs')).dy),
        );
        expect(find.byType(TempoStateView), findsNothing);
        expect(server.searches, isEmpty);
      },
      recents: ['kadhal', 'sid sriram', 'nenjukkule', 'roja', 'rain songs'],
    );

    _pageTest('with no searches yet, today\'s short message stays', (
      tester,
      server,
      ui,
      recent,
    ) async {
      await _open(tester, ui, recent);
      expect(find.byType(RecentSearchesList), findsNothing);
      expect(find.text('Search your library'), findsOneWidget);
    });

    _pageTest(
      'tapping a search puts it in the box and runs it at once',
      (tester, server, ui, recent) async {
        await _open(tester, ui, recent);
        await tester.tap(find.byKey(const Key('recent-row-1')));
        // No wait for the typing pause.
        await tester.pump();
        await settleScreen(tester);
        expect(_fieldText(tester), 'sid sriram');
        expect(server.searches, ['sid sriram']);
        expect(find.byType(TopResultCard), findsOneWidget);
        expect(find.byType(RecentSearchesList), findsNothing);
      },
      recents: ['kadhal', 'sid sriram'],
    );

    _pageTest(
      'the arrow only puts the words back, to change them first',
      (tester, server, ui, recent) async {
        await _open(tester, ui, recent);
        await tester.tap(find.byKey(const Key('recent-fill-1')));
        await tester.pump();
        expect(_fieldText(tester), 'sid sriram');
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(
          field.controller!.selection,
          const TextSelection.collapsed(offset: 10),
        );
        expect(server.searches, isEmpty);
        // The search runs after the same short pause as typing does.
        await tester.pump(const Duration(milliseconds: 200));
        await settleScreen(tester);
        expect(server.searches, ['sid sriram']);
      },
      recents: ['kadhal', 'sid sriram'],
    );

    _pageTest('Clear forgets them all and keeps the box', (
      tester,
      server,
      ui,
      recent,
    ) async {
      await _open(tester, ui, recent);
      await tester.tap(find.byKey(const Key('recent-clear')));
      await tester.pump();
      expect(find.byType(RecentSearchesList), findsNothing);
      expect(find.text('Search your library'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(recent.read(_scope), isEmpty);
    }, recents: ['kadhal', 'sid sriram']);

    _pageTest('playing a result remembers the search that found it', (
      tester,
      server,
      ui,
      recent,
    ) async {
      final handler = FakeHandler();
      await _open(tester, ui, recent, handler: handler);
      await _type(tester, '  Night   songs ');
      // Looking is not enough.
      expect(_container(tester).read(recentSearchesProvider), isEmpty);
      await tester.tap(find.byType(TrackRow).first);
      await tester.pump();
      expect(_container(tester).read(recentSearchesProvider), ['Night songs']);
      expect(recent.read(_scope), ['Night songs']);
      expect(handler.loaded, hasLength(1));
    });

    _pageTest('the Top result card remembers the search too', (
      tester,
      server,
      ui,
      recent,
    ) async {
      await _open(tester, ui, recent);
      await _type(tester, 'night');
      await tester.tap(find.byKey(const Key('top-result')));
      await tester.pump();
      expect(recent.read(_scope), ['night']);
    });

    _pageTest(
      'a search is moved to the front when it is played again, and five are kept',
      (tester, server, ui, recent) async {
        await _open(tester, ui, recent);
        await _type(tester, 'NIGHT');
        await tester.tap(find.byKey(const Key('top-result')));
        await tester.pump();
        expect(recent.read(_scope), ['NIGHT', 'a', 'b', 'c', 'd']);
      },
      recents: ['a', 'night', 'b', 'c', 'd'],
    );

    _pageTest('a search that found nothing is not remembered', (
      tester,
      server,
      ui,
      recent,
    ) async {
      server.found = [];
      await _open(tester, ui, recent);
      await _type(tester, 'zzzz');
      expect(find.text('No results'), findsOneWidget);
      expect(recent.read(_scope), isEmpty);
      expect(recent.writes, 0);
    });

    _pageTest(
      'the list fits at 1.3x text with a long search and right to left text',
      (tester, server, ui, recent) async {
        await _open(tester, ui, recent, scale: 1.3);
        expect(tester.takeException(), isNull);
        expect(find.byType(RecentSearchesList), findsOneWidget);
      },
      recents: [Edge.longTitle, Edge.arabic, Edge.japanese, Edge.emoji, 'x'],
    );
  });

  group('nothing found: the Ask card', () {
    _pageTest('the message is followed by the Ask card with the words', (
      tester,
      server,
      ui,
      recent,
    ) async {
      server.found = [];
      await _open(tester, ui, recent, onAsk: () {});
      await _type(tester, 'taylor swift');
      expect(find.text('No results'), findsOneWidget);
      expect(
        find.text('Nothing in your library matches "taylor swift".'),
        findsOneWidget,
      );
      final card = tester.widget<AskTempoCard>(find.byType(AskTempoCard));
      expect(card.query, 'taylor swift');
      expect(
        tester.getTopLeft(find.byType(AskTempoCard)).dy,
        greaterThan(tester.getBottomLeft(find.text('No results')).dy),
      );
      expect(tester.takeException(), isNull);
    });

    _pageTest('Ask Tempo holds the words for the assistant and opens it', (
      tester,
      server,
      ui,
      recent,
    ) async {
      server.found = [];
      var asked = 0;
      await _open(tester, ui, recent, onAsk: () => asked++);
      await _type(tester, 'taylor swift');
      await tester.tap(find.byKey(const Key('ask-card-button')));
      await tester.pump();
      expect(asked, 1);
      expect(_container(tester).read(assistantHandoffProvider), 'taylor swift');
    });

    _pageTest(
      'with the assistant off there is no card, only the message',
      (tester, server, ui, recent) async {
        server.found = [];
        await _open(tester, ui, recent, onAsk: () {});
        await _type(tester, 'taylor swift');
        expect(find.text('No results'), findsOneWidget);
        expect(find.byType(AskTempoCard), findsNothing);
      },
      make: _assistantOff,
    );

    _pageTest('with nowhere to hand the words to there is no card', (
      tester,
      server,
      ui,
      recent,
    ) async {
      server.found = [];
      await _open(tester, ui, recent);
      await _type(tester, 'taylor swift');
      expect(find.text('No results'), findsOneWidget);
      expect(find.byType(AskTempoCard), findsNothing);
    });

    _pageTest('message and card fit at 1.3x text with long words', (
      tester,
      server,
      ui,
      recent,
    ) async {
      server.found = [];
      await _open(tester, ui, recent, onAsk: () {}, scale: 1.3);
      await _type(tester, '${Edge.longTitle} ${Edge.arabic}');
      expect(find.byType(AskTempoCard), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the page background', () {
    _pageTest('all three looks sit on the Library\'s Deeper wash', (
      tester,
      server,
      ui,
      recent,
    ) async {
      await _open(tester, ui, recent);
      expect(find.byKey(const Key('deeper-wash')), findsOneWidget);
      await _type(tester, 'night');
      expect(find.byType(TopResultCard), findsOneWidget);
      expect(find.byKey(const Key('deeper-wash')), findsOneWidget);
      server.found = [];
      await _type(tester, 'zzzz');
      expect(find.text('No results'), findsOneWidget);
      expect(find.byKey(const Key('deeper-wash')), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    _pageTest('the wash is behind the title, which keeps its size', (
      tester,
      server,
      ui,
      recent,
    ) async {
      await _open(tester, ui, recent);
      final wash = tester.getRect(find.byKey(const Key('deeper-wash')));
      expect(wash.top, 0);
      expect(wash.height, TempoTokens.wash.deepHeight);
      final title = tester.widget<Text>(find.text('Search'));
      expect(title.style!.fontSize, TempoTokens.type.displayLarge.fontSize);
    });
  });

  group('in the app', () {
    clientTestWidgets(
      'Ask Tempo in Nothing found opens the Assistant and sends the words',
      (tester) async {
        final ui = AssistantUi();
        addTearDown(ui.dispose);
        await showAssistant(
          tester,
          ui,
          const HomeScreen(),
          handler: FakeHandler(),
        );
        await settleScreen(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(TempoNavBar),
            matching: find.byIcon(Icons.search_rounded),
          ),
        );
        await settleUi(tester);
        await tester.enterText(find.byType(TextField), 'taylor swift');
        await tester.pump(const Duration(milliseconds: 200));
        await settleScreen(tester);
        await tester.tap(find.byKey(const Key('ask-card-button')));
        await settleUi(tester);
        await settleScreen(tester);

        expect(find.byType(ChatPage), findsOneWidget);
        expect(find.text('taylor swift'), findsWidgets);
        expect(ui.backend.requests, hasLength(1));
        expect(ui.backend.requests.single.message, 'taylor swift');
      },
      respond: (req) async => req.url.path == '/tracks/search'
          ? jsonResponse(<Object>[])
          : LibraryServer().call(req),
    );

    // The Ask card in the app shell, before the person has agreed to what the
    // assistant sends: the consent screen shows first.
    Future<void> askFromConsent(WidgetTester tester, AssistantUi ui) async {
      await showAssistant(
        tester,
        ui,
        const HomeScreen(),
        handler: FakeHandler(),
      );
      await settleScreen(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(TempoNavBar),
          matching: find.byIcon(Icons.search_rounded),
        ),
      );
      await settleUi(tester);
      await tester.enterText(find.byType(TextField), 'taylor swift');
      await tester.pump(const Duration(milliseconds: 200));
      await settleScreen(tester);
      await tester.tap(find.byKey(const Key('ask-card-button')));
      await settleUi(tester);
      await settleScreen(tester);
    }

    clientTestWidgets(
      'before consent the words wait, and are sent once the person agrees',
      (tester) async {
        final ui = AssistantUi(consentAccepted: false);
        addTearDown(ui.dispose);
        await askFromConsent(tester, ui);
        expect(
          find.byKey(const Key('assistant-consent-accept')),
          findsOneWidget,
        );
        expect(ui.backend.requests, isEmpty);

        await tester.tap(find.byKey(const Key('assistant-consent-accept')));
        await settleUi(tester);
        await settleScreen(tester);
        expect(ui.backend.requests, hasLength(1));
        expect(ui.backend.requests.single.message, 'taylor swift');
      },
      respond: (req) async => req.url.path == '/tracks/search'
          ? jsonResponse(<Object>[])
          : LibraryServer().call(req),
    );

    clientTestWidgets(
      'saying no to the consent drops the words instead of sending them later',
      (tester) async {
        final ui = AssistantUi(consentAccepted: false);
        addTearDown(ui.dispose);
        await askFromConsent(tester, ui);
        await tester.tap(find.byKey(const Key('assistant-consent-decline')));
        await settleUi(tester);
        expect(
          ProviderScope.containerOf(
            tester.element(find.byType(HomeScreen)),
          ).read(assistantHandoffProvider),
          isNull,
        );
        expect(ui.backend.requests, isEmpty);
      },
      respond: (req) async => req.url.path == '/tracks/search'
          ? jsonResponse(<Object>[])
          : LibraryServer().call(req),
    );
  });
}
