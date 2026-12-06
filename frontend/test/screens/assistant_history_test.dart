import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/history.dart';
import 'package:tempo/src/views/assistant/chat_page.dart';

import '../assistant/ui_support.dart';
import '../support/screen_harness.dart' show TestCovers, loadBundledFonts;

const _history = Key('assistant-history');
const _retry = Key('assistant-history-retry');
Key _item(int id) => Key('assistant-history-item-$id');

void main() {
  late AssistantUi ui;
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });
  setUp(() => ui = AssistantUi());
  tearDown(() => ui.dispose());

  ChatSummary summary(
    int id,
    String title, {
    Duration ago = const Duration(hours: 2),
    int turns = 3,
  }) => ChatSummary(
    id: id,
    title: title,
    updatedAt: ui.now.subtract(ago),
    turns: turns,
  );

  Future<void> open(WidgetTester tester) =>
      showAssistant(tester, ui, ChatPage(onUseSearch: () {}));

  Future<void> openList(WidgetTester tester) async {
    await tester.tap(find.byKey(_history));
    await settleUi(tester);
  }

  group('the list of earlier chats', () {
    testWidgets('is there from the first page, before any message', (
      tester,
    ) async {
      await open(tester);
      expect(find.byKey(_history), findsOneWidget);
      expect(find.byTooltip('History'), findsOneWidget);
    });

    testWidgets('shows each chat, newest first, with when and how many', (
      tester,
    ) async {
      ui.backend.chatList = [
        summary(3, 'Songs like Kadal', ago: const Duration(minutes: 5)),
        summary(2, 'A playlist for Sunday', turns: 1),
        summary(1, 'What is playing?', ago: const Duration(days: 3), turns: 12),
      ];
      await open(tester);
      await openList(tester);
      expect(find.text('Songs like Kadal'), findsOneWidget);
      expect(find.text('A playlist for Sunday'), findsOneWidget);
      expect(find.text('5 min ago · 3 questions'), findsOneWidget);
      expect(find.text('2 hours ago · 1 question'), findsOneWidget);
      expect(find.text('3 days ago · 12 questions'), findsOneWidget);
      final y = [
        for (final id in [3, 2, 1]) tester.getTopLeft(find.byKey(_item(id))).dy,
      ];
      expect(y[0], lessThan(y[1]));
      expect(y[1], lessThan(y[2]));
    });

    testWidgets('says so while it loads', (tester) async {
      ui.backend.chatList = [summary(3, 'Songs like Kadal')];
      await open(tester);
      await tester.tap(find.byKey(_history));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await settleUi(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('says there are none yet', (tester) async {
      await open(tester);
      await openList(tester);
      expect(find.text('No earlier chats yet'), findsOneWidget);
    });

    testWidgets('says when it cannot load, and Try again loads it again', (
      tester,
    ) async {
      ui.backend.chatList = Exception('server down');
      await open(tester);
      await openList(tester);
      expect(find.text("Couldn't load your chats"), findsOneWidget);
      expect(find.byKey(_retry), findsOneWidget);
      ui.backend.chatList = [summary(3, 'Songs like Kadal')];
      await tester.tap(find.byKey(_retry));
      await settleUi(tester);
      expect(find.text("Couldn't load your chats"), findsNothing);
      expect(find.byKey(_item(3)), findsOneWidget);
    });
  });

  group('opening one', () {
    StoredChat stored(int id) => StoredChat(
      id: id,
      title: 'Songs like Kadal',
      turns: 1,
      messages: const [
        StoredMessage(role: ChatRole.user, text: 'Songs like Kadal'),
        StoredMessage(
          role: ChatRole.assistant,
          text: 'Here are four slow ones.',
        ),
      ],
    );

    testWidgets('puts its words in the thread and closes the list', (
      tester,
    ) async {
      ui.backend.chatList = [summary(3, 'Songs like Kadal')];
      ui.backend.storedChats[3] = stored(3);
      await open(tester);
      await openList(tester);
      await tester.tap(find.byKey(_item(3)));
      await settleUi(tester);
      expect(ui.backend.openedChats, [3]);
      expect(find.byKey(_item(3)), findsNothing);
      expect(find.text('No earlier chats yet'), findsNothing);
      expect(find.text('Here are four slow ones.'), findsOneWidget);
      expect(find.text('What do you want to hear?'), findsNothing);
      expect(find.byKey(const Key('assistant-new-chat')), findsOneWidget);
    });

    testWidgets('a chat that cannot be opened says so and changes nothing', (
      tester,
    ) async {
      ui.backend.script = (_) => [
        const DeltaEvent('Ok.'),
        const DoneEvent(conversationId: 1, turns: 1),
      ];
      ui.backend.chatList = [summary(9, 'Gone')];
      await open(tester);
      await tester.enterText(find.byKey(const Key('assistant-input')), 'hello');
      await tester.pump();
      await tester.tap(find.byKey(const Key('assistant-send')));
      await settleUi(tester);
      await openList(tester);
      await tester.tap(find.byKey(_item(9)));
      await settleUi(tester);
      expect(find.text("Couldn't open that chat"), findsOneWidget);
      expect(find.byKey(_item(9)), findsNothing, reason: 'the list closed');
      expect(find.text('Ok.'), findsOneWidget);
      expect(find.text('hello'), findsOneWidget);
    });
  });
}
