import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/status.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/auth/session.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/assistant_orb.dart';
import 'package:tempo/src/views/assistant/assistant_page.dart';
import 'package:tempo/src/views/assistant/chat_page.dart';
import 'package:tempo/src/views/settings.dart';

import '../assistant/support.dart'
    show FakeAssistantBackend, offStatus, onStatus, testConsent;
import '../assistant/ui_support.dart';
import '../support/screen_harness.dart';

const _admin = Session(token: 'admin-token', username: 'ana', role: 'admin');
const _member = Session(token: 'member-token', username: 'bo', role: 'user');

const _title = 'The assistant is not set up on this server';
const _adminWords =
    'An admin can turn it on with a model key in the server settings. '
    'Search, playlists and playback work as usual.';
const _memberWords =
    'Ask the person who runs this server to turn it on. '
    'Search, playlists and playback work as usual.';

const _off = Key('assistant-off');
const _loading = Key('assistant-loading');
const _useSearch = Key('assistant-off-use-search');
const _who = Key('assistant-off-who');
const _whoLine = Key('assistant-off-who-line');
const _group = Key('settings-group-Assistant');
const _offRow = Key('settings-row-assistant-off');

/// A server whose first answer to "is the assistant on?" comes when the test
/// says so, as a slow network does.
class _SlowStatusBackend extends FakeAssistantBackend {
  final gate = Completer<void>();

  @override
  Future<AssistantStatus> status() async {
    await gate.future;
    return super.status();
  }
}

/// [home] under the real app with the assistant fakes, signed in as [session]
/// (nobody when null).
Future<void> _show(
  WidgetTester tester,
  AssistantUi ui,
  Widget home, {
  Session? session,
  FakeAssistantBackend? backend,
}) async {
  setPhone(tester);
  await tester.pumpWidget(
    host(
      Scaffold(body: home),
      overrides: [
        ...ui.overrides,
        if (backend != null)
          assistantBackendProvider.overrideWithValue(backend),
        if (session != null) initialSessionProvider.overrideWithValue(session),
      ],
    ),
  );
  await settleUi(tester);
}

Widget _page({VoidCallback? onUseSearch}) =>
    AssistantPage(onUseSearch: onUseSearch ?? () {}, onLeave: () {});

ProviderContainer _container(WidgetTester tester, Type of) =>
    ProviderScope.containerOf(tester.element(find.byType(of)));

void main() {
  setUpAll(loadBundledFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  late AssistantUi ui;
  setUp(() => ui = AssistantUi(available: null, consentAccepted: false));
  tearDown(() => ui.dispose());

  group('the off page', () {
    testWidgets('has the dim orb, the title and the words for an admin', (
      tester,
    ) async {
      ui.backend.statusResult = offStatus;
      await _show(tester, ui, _page(), session: _admin);

      expect(find.byKey(_off), findsOneWidget);
      final orb = tester.widget<AssistantOrb>(find.byType(AssistantOrb));
      expect(orb.size, 120);
      expect(orb.mood, AssistantOrbMood.dim);
      expect(find.text(_title), findsOneWidget);
      expect(find.text(_adminWords), findsOneWidget);
      expect(find.text(_memberWords), findsNothing);
      expect(find.text('Use search'), findsOneWidget);
      expect(find.text('Who can turn it on?'), findsOneWidget);
    });

    testWidgets('tells a member to ask the person who runs the server', (
      tester,
    ) async {
      ui.backend.statusResult = offStatus;
      await _show(tester, ui, _page(), session: _member);

      expect(find.text(_memberWords), findsOneWidget);
      expect(find.text(_adminWords), findsNothing);
    });

    testWidgets('is laid out as the board draws it', (tester) async {
      ui.backend.statusResult = offStatus;
      await _show(tester, ui, _page(), session: _admin);

      final orb = tester.getRect(find.byType(AssistantOrb));
      final title = tester.getRect(find.text(_title));
      final words = tester.getRect(find.text(_adminWords));
      final buttons = tester.getRect(find.byKey(_useSearch));
      expect(
        title.top - orb.bottom,
        20,
        reason: 'the title is 20 under the orb',
      );
      expect(words.width, lessThanOrEqualTo(300));
      expect(
        buttons.top - words.bottom,
        20,
        reason: 'buttons 20 under the text',
      );
      // Centred in the page, not pushed to a side.
      expect(orb.center.dx, closeTo(180, 0.5));
      expect(title.center.dx, closeTo(180, 0.5));

      final titleStyle = tester.widget<Text>(find.text(_title)).style!;
      expect(titleStyle.fontSize, TempoTokens.type.titleMedium.fontSize);
      expect(
        tester.widget<Text>(find.text(_title)).textAlign,
        TextAlign.center,
      );
      final wordsStyle = tester.widget<Text>(find.text(_adminWords)).style!;
      expect(wordsStyle.fontSize, TempoTokens.type.bodySmall.fontSize);
      expect(wordsStyle.color, TempoTokens.colors.textSecondary);
    });

    testWidgets('Use search is a filled button with a search icon', (
      tester,
    ) async {
      ui.backend.statusResult = offStatus;
      var taps = 0;
      await _show(
        tester,
        ui,
        _page(onUseSearch: () => taps++),
        session: _admin,
      );

      expect(find.byKey(_useSearch), findsOneWidget);
      expect(tester.widget(find.byKey(_useSearch)), isA<FilledButton>());
      expect(
        find.descendant(
          of: find.byKey(_useSearch),
          matching: find.byIcon(Icons.search_rounded),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(_useSearch));
      await tester.pump();
      expect(taps, 1);
    });

    testWidgets('Who can turn it on? opens one more line, and closes it', (
      tester,
    ) async {
      ui.backend.statusResult = offStatus;
      await _show(tester, ui, _page(), session: _admin);

      expect(find.byKey(_whoLine), findsNothing);
      await tester.tap(find.byKey(_who));
      await settleUi(tester);
      expect(find.byKey(_whoLine), findsOneWidget);
      expect(
        find.textContaining('Nothing about your music or your account changes'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(_who));
      await settleUi(tester);
      expect(find.byKey(_whoLine), findsNothing);
    });

    testWidgets('has the soft wash behind it', (tester) async {
      ui.backend.statusResult = offStatus;
      await _show(tester, ui, _page(), session: _admin);

      final wash = find.descendant(
        of: find.byKey(_off),
        matching: find.byWidgetPredicate(
          (w) => w is Positioned && w.height == TempoTokens.size.washHeight,
        ),
      );
      expect(wash, findsOneWidget);
    });
  });

  group('instead of the consent screen', () {
    testWidgets('shows when the status says off and never asks for consent', (
      tester,
    ) async {
      ui.backend.statusResult = offStatus;
      await _show(tester, ui, _page(), session: _admin);

      expect(find.byKey(_off), findsOneWidget);
      expect(find.text(testConsent.text), findsNothing);
      expect(find.byKey(const Key('assistant-consent-accept')), findsNothing);
      expect(ui.backend.consentCalls, 0);
    });

    testWidgets('shows for a server that has no assistant at all (404)', (
      tester,
    ) async {
      ui.backend.statusResult = const HttpStatusException(404);
      await _show(tester, ui, _page(), session: _admin);

      expect(find.byKey(_off), findsOneWidget);
      expect(ui.backend.consentCalls, 0);
    });

    testWidgets('shows when the server says it is unavailable (503)', (
      tester,
    ) async {
      ui.backend.statusResult = const HttpStatusException(503);
      await _show(tester, ui, _page(), session: _admin);

      expect(find.byKey(_off), findsOneWidget);
      expect(ui.backend.consentCalls, 0);
    });

    testWidgets('a remembered off answer holds when the server cannot be '
        'reached', (tester) async {
      ui = AssistantUi(available: false, consentAccepted: false);
      ui.backend.statusResult = NetworkException(Uri.parse('http://x'));
      await _show(tester, ui, _page(), session: _admin);

      expect(find.byKey(_off), findsOneWidget);
      expect(ui.backend.consentCalls, 0);
    });

    testWidgets('an assistant that is on still goes to consent first', (
      tester,
    ) async {
      ui.backend.statusResult = onStatus();
      await _show(tester, ui, _page(), session: _admin);

      expect(find.byKey(_off), findsNothing);
      expect(find.text(testConsent.text), findsOneWidget);
      expect(ui.backend.consentCalls, 1);
    });

    testWidgets('an assistant that is on and agreed to opens the chat', (
      tester,
    ) async {
      ui = AssistantUi(available: null);
      await _show(tester, ui, _page(), session: _admin);

      expect(find.byKey(_off), findsNothing);
      expect(find.byType(ChatPage), findsOneWidget);
    });

    testWidgets('turned on while the page shows, it moves on to consent', (
      tester,
    ) async {
      ui.backend.statusResult = offStatus;
      await _show(tester, ui, _page(), session: _admin);
      expect(find.byKey(_off), findsOneWidget);

      ui.backend.statusResult = onStatus();
      await _container(
        tester,
        AssistantPage,
      ).read(assistantAvailabilityProvider.notifier).refresh();
      await settleUi(tester);

      expect(find.byKey(_off), findsNothing);
      expect(find.text(testConsent.text), findsOneWidget);
    });
  });

  group('the first time, before the server has answered', () {
    testWidgets('a quiet loading state shows, not the off page', (
      tester,
    ) async {
      final slow = _SlowStatusBackend();
      ui = AssistantUi(
        available: null,
        consentAccepted: false,
        fakeBackend: false,
      );
      await _show(tester, ui, _page(), session: _admin, backend: slow);

      expect(find.byKey(_loading), findsOneWidget);
      expect(find.byKey(_off), findsNothing);
      expect(find.text(_title), findsNothing);
      expect(slow.consentCalls, 0);

      slow.statusResult = offStatus;
      slow.gate.complete();
      await settleUi(tester);

      expect(find.byKey(_loading), findsNothing);
      expect(find.byKey(_off), findsOneWidget);
      expect(slow.consentCalls, 0);
    });

    testWidgets('and goes to the consent screen when it turns out to be on', (
      tester,
    ) async {
      final slow = _SlowStatusBackend();
      ui = AssistantUi(
        available: null,
        consentAccepted: false,
        fakeBackend: false,
      );
      await _show(tester, ui, _page(), session: _admin, backend: slow);
      expect(find.byKey(_loading), findsOneWidget);

      slow.gate.complete();
      await settleUi(tester);

      expect(find.byKey(_loading), findsNothing);
      expect(find.text(testConsent.text), findsOneWidget);
    });
  });

  group('the Assistant group in Settings', () {
    Future<void> openSettings(
      WidgetTester tester, {
      FakeAssistantBackend? backend,
    }) async {
      await _show(
        tester,
        ui,
        const SettingsView(),
        session: _member,
        backend: backend,
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('shows one read-only row when the assistant is off', (
      tester,
    ) async {
      ui.backend.statusResult = offStatus;
      await openSettings(tester);

      expect(find.byKey(_group), findsOneWidget);
      expect(find.byKey(_offRow), findsOneWidget);
      Finder inRow(String text) =>
          find.descendant(of: find.byKey(_offRow), matching: find.text(text));
      expect(inRow('Assistant'), findsOneWidget);
      expect(inRow('Not set up on this server'), findsOneWidget);
      expect(inRow('Off'), findsOneWidget);
      // Nothing in the group to change or open.
      expect(find.byKey(const Key('settings-row-voice')), findsNothing);
      expect(find.byKey(const Key('settings-row-spoken')), findsNothing);
      expect(find.byKey(const Key('settings-row-captions')), findsNothing);
      expect(find.byKey(const Key('settings-switch-spoken')), findsNothing);
      expect(find.byKey(const Key('settings-switch-captions')), findsNothing);
      expect(
        find.descendant(of: find.byKey(_group), matching: find.byType(Switch)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(_offRow),
          matching: find.byIcon(Icons.chevron_right_rounded),
        ),
        findsNothing,
      );
    });

    testWidgets('is the same row for a server with no assistant (404)', (
      tester,
    ) async {
      ui.backend.statusResult = const HttpStatusException(404);
      await openSettings(tester);

      expect(find.byKey(_offRow), findsOneWidget);
    });

    testWidgets('is exactly as it was when the assistant is on', (
      tester,
    ) async {
      ui.backend.statusResult = onStatus();
      await openSettings(tester);

      expect(find.byKey(_group), findsOneWidget);
      expect(find.byKey(_offRow), findsNothing);
      expect(find.byKey(const Key('settings-row-voice')), findsOneWidget);
      expect(find.byKey(const Key('settings-switch-spoken')), findsOneWidget);
      expect(find.byKey(const Key('settings-switch-captions')), findsOneWidget);
    });

    testWidgets('does not say "not set up" before the server has answered', (
      tester,
    ) async {
      final slow = _SlowStatusBackend();
      ui = AssistantUi(available: null, fakeBackend: false);
      await openSettings(tester, backend: slow);

      expect(find.byKey(_offRow), findsNothing);
      expect(find.text('Not set up on this server'), findsNothing);

      slow.statusResult = offStatus;
      slow.gate.complete();
      await settleUi(tester);
      expect(find.byKey(_offRow), findsOneWidget);
    });
  });
}
