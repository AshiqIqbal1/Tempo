import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/call_providers.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/calls/call_prompt.dart';
import 'package:tempo/src/calls/contacts_port.dart';
import 'package:tempo/src/views/assistant/chat_page.dart';

import '../assistant/ui_support.dart';
import '../calls/fake_calls.dart';
import '../support/screen_harness.dart'
    show TestCovers, loadBundledFonts, setPhone;

// The chat page when the person asks to call someone: the prompt card, the
// cards to choose from, the note once the dialer is open, the Contacts
// explanation and the lines for what goes wrong. Every name and number here is
// made up. Most tests end on the same fact: the server was asked nothing.

const _input = Key('assistant-input');
const _send = Key('assistant-send');
const _callRow = Key('assistant-example-4');

const _confirmCard = Key('call-confirm-card');
const _confirmCall = Key('call-confirm');
const _cancel = Key('call-cancel');
const _explainContinue = Key('call-explain-continue');
const _explainMore = Key('call-explain-more');
const _sheetContinue = Key('call-sheet-continue');
const _sheetClose = Key('call-sheet-close');
const _openSettings = Key('call-open-settings');
const _phoneContinue = Key('call-phone-continue');
const _note = Key('call-opened-note');

Key _option(int i) => Key('call-option-$i');
Key _optionCall(int i) => Key('call-option-call-$i');

void main() {
  late AssistantUi ui;
  late FakeContacts contacts;
  late FakeDialer dialer;

  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });
  setUp(() {
    // Most of these tests are about the question that is asked first, so
    // direct calls are off unless a test turns them on.
    ui = AssistantUi(
      settings: const AssistantSettings(placeCallsDirectly: false),
    );
    contacts = FakeContacts(ContactsStatus.granted, list: phoneBook);
    dialer = FakeDialer();
  });
  tearDown(() => ui.dispose());

  Future<void> open(
    WidgetTester tester, {
    double textScale = 1.0,
    ContactsStatus status = ContactsStatus.granted,
  }) async {
    contacts.current = status;
    setPhone(tester, textScale: textScale);
    await tester.pumpWidget(
      ui.app(
        ChatPage(onUseSearch: () {}),
        extraOverrides: [
          contactsPortProvider.overrideWithValue(contacts),
          dialerPortProvider.overrideWithValue(dialer),
        ],
      ),
    );
    await settleUi(tester);
  }

  Future<void> say(WidgetTester tester, String text) async {
    await tester.enterText(find.byKey(_input), text);
    await tester.pump();
    await tester.tap(find.byKey(_send));
    await settleUi(tester);
  }

  void expectServerSilent() {
    expect(ui.backend.resolved, isEmpty, reason: 'no /voice/resolve');
    expect(ui.backend.requests, isEmpty, reason: 'no /assistant/chat');
  }

  group('the prompt card', () {
    testWidgets('shows who will be called: name, label and number', (
      tester,
    ) async {
      await open(tester);
      await say(tester, 'call Dad');
      expect(find.byKey(_confirmCard), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(_confirmCard),
          matching: find.text('Dad'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Mobile'), findsWidgets);
      expect(find.textContaining('+61 400 000 121'), findsOneWidget);
      expect(find.text('Call Dad, mobile?'), findsOneWidget);
      expect(find.byKey(_confirmCall), findsOneWidget);
      expect(find.byKey(_cancel), findsOneWidget);
      expect(dialer.dialed, isEmpty, reason: 'nothing dials before a tap');
      expectServerSilent();
    });

    testWidgets('a number in another country says International', (
      tester,
    ) async {
      await open(tester);
      await say(tester, 'call Aunt Beatrix');
      expect(find.text('International'), findsOneWidget);
      expect(find.textContaining('+44 20 7946 0001'), findsOneWidget);
      expect(
        find.text('Call Aunt Beatrix, mobile, international number?'),
        findsOneWidget,
      );
    });

    testWidgets('a guess says what was heard and still asks', (tester) async {
      await open(tester);
      await say(tester, 'call Dann Smith');
      expect(find.byKey(_confirmCard), findsOneWidget);
      expect(find.textContaining('I think you mean Dan Smith'), findsOneWidget);
      expect(find.textContaining('Dann Smith'), findsWidgets);
      expect(dialer.dialed, isEmpty);
      expectServerSilent();
    });

    testWidgets('Call opens the phone app with the number, pauses the music '
        'and leaves the note with no Undo', (tester) async {
      ui.player.playing = true;
      await open(tester);
      await say(tester, 'call Dad');
      await tester.tap(find.byKey(_confirmCall));
      await settleUi(tester);
      expect(dialer.dialed, ['+61400000121']);
      expect(ui.player.playing, isFalse, reason: 'paused at the hand-off');
      expect(find.byKey(_note), findsOneWidget);
      expect(find.text('Opened the phone app for Dad'), findsOneWidget);
      expect(find.byKey(_confirmCard), findsNothing);
      expect(find.textContaining('Undo'), findsNothing);
      expect(find.textContaining('Calling'), findsNothing);
      expectServerSilent();
    });

    testWidgets('Cancel closes the card, dials nothing, leaves the music', (
      tester,
    ) async {
      ui.player.playing = true;
      await open(tester);
      await say(tester, 'call Dad');
      await tester.tap(find.byKey(_cancel));
      await settleUi(tester);
      expect(find.byKey(_confirmCard), findsNothing);
      expect(find.text("Okay, I won't call Dad."), findsOneWidget);
      expect(dialer.dialed, isEmpty);
      expect(ui.player.playing, isTrue);
      expectServerSilent();
    });

    testWidgets('a second tap on Call does not dial twice', (tester) async {
      await open(tester);
      await say(tester, 'call Dad');
      await tester.tap(find.byKey(_confirmCall));
      await tester.tap(find.byKey(_confirmCall), warnIfMissed: false);
      await settleUi(tester);
      expect(dialer.dialed, hasLength(1));
    });

    testWidgets('the card is spoken as one button with the name and label', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      await say(tester, 'call Dad');
      expect(find.bySemanticsLabel('Call Dad, mobile'), findsOneWidget);
      expect(find.bySemanticsLabel('Cancel the call'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('the card goes when the phone leaves the app, and nothing '
        'dials', (tester) async {
      await open(tester);
      await say(tester, 'call Dad');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await settleUi(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settleUi(tester);
      expect(find.byKey(_confirmCard), findsNothing);
      expect(dialer.dialed, isEmpty);
    });

    testWidgets('a long name and a large text size do not overflow', (
      tester,
    ) async {
      contacts.list = [
        contactEntry('Alexandria Bartholomew-Featherstonehaugh', const [
          ContactNumber(number: '0400 000 199', label: 'Mobile'),
        ]),
      ];
      await open(tester, textScale: 2.0);
      await say(tester, 'call Alexandria');
      expect(find.byKey(_confirmCard), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('choosing', () {
    testWidgets('several people are cards, each with Call; a tap is the '
        'confirmation', (tester) async {
      await open(tester);
      await say(tester, 'call John');
      expect(find.byKey(_option(0)), findsOneWidget);
      expect(find.byKey(_option(1)), findsOneWidget);
      expect(find.byKey(_option(2)), findsOneWidget);
      expect(find.byKey(_optionCall(0)), findsOneWidget);
      expect(find.text('Which John do you mean?'), findsOneWidget);
      expect(find.textContaining('•••• 0131'), findsOneWidget);
      expect(find.textContaining('0400 000 131'), findsNothing);
      expect(dialer.dialed, isEmpty);
      await tester.tap(find.byKey(_option(1)));
      await settleUi(tester);
      expect(dialer.dialed, hasLength(1));
      expect(find.byKey(_note), findsOneWidget);
      expectServerSilent();
    });

    testWidgets('several numbers are cards named by their label', (
      tester,
    ) async {
      await open(tester);
      await say(tester, 'call Priya');
      expect(
        find.text('Which number for Priya: work or home?'),
        findsOneWidget,
      );
      expect(find.byKey(_option(0)), findsOneWidget);
      expect(find.textContaining('Work'), findsWidgets);
      expect(find.textContaining('Home'), findsWidgets);
      await tester.tap(find.byKey(_optionCall(0)));
      await settleUi(tester);
      expect(dialer.dialed, hasLength(1));
    });

    testWidgets('Cancel is under the cards and dials nothing', (tester) async {
      await open(tester);
      await say(tester, 'call John');
      await tester.tap(find.byKey(_cancel));
      await settleUi(tester);
      expect(find.byKey(_option(0)), findsNothing);
      expect(dialer.dialed, isEmpty);
      expectServerSilent();
    });

    testWidgets('each card is a button named for the person and the label', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      await say(tester, 'call John');
      expect(find.bySemanticsLabel(RegExp('^Call John Adams')), findsOneWidget);
      semantics.dispose();
    });
  });

  group('direct calls', () {
    Future<void> openDirect(WidgetTester tester, {bool asked = true}) async {
      await ui.storage.writeSettings(const AssistantSettings());
      if (asked) await ui.storage.writePhoneAsked();
      await open(tester);
    }

    testWidgets('a sure name rings at once: no card, only the note', (
      tester,
    ) async {
      dialer.callAllowed = true;
      await openDirect(tester);
      await say(tester, 'call Dad');
      expect(find.byKey(_confirmCard), findsNothing);
      expect(find.byKey(_note), findsOneWidget);
      expect(find.text('Calling Dad'), findsOneWidget);
      expect(dialer.called, ['+61400000121']);
      expect(dialer.dialed, isEmpty);
      expectServerSilent();
    });

    testWidgets('the first call explains the permission, then rings', (
      tester,
    ) async {
      dialer.callAllowed = false;
      await openDirect(tester, asked: false);
      await say(tester, 'call Dad');
      expect(find.text(phoneExplainLine), findsOneWidget);
      expect(find.byKey(_phoneContinue), findsOneWidget);
      expect(find.byKey(_cancel), findsOneWidget);
      expect(dialer.permissionRequests, 0, reason: 'asked only after Continue');
      expect(dialer.called, isEmpty);
      await tester.tap(find.byKey(_phoneContinue));
      await settleUi(tester);
      expect(dialer.permissionRequests, 1);
      expect(dialer.called, ['+61400000121']);
      expect(find.text('Calling Dad'), findsOneWidget);
      expect(find.byKey(_phoneContinue), findsNothing);
      expectServerSilent();
    });

    testWidgets('a refusal opens the phone app and the note says so', (
      tester,
    ) async {
      dialer
        ..callAllowed = false
        ..permissionAnswer = false;
      await openDirect(tester, asked: false);
      await say(tester, 'call Dad');
      await tester.tap(find.byKey(_phoneContinue));
      await settleUi(tester);
      expect(dialer.called, isEmpty);
      expect(dialer.dialed, ['+61400000121']);
      expect(
        find.text(
          "Couldn't place the call directly, opened the phone app for Dad",
        ),
        findsOneWidget,
      );
    });
  });

  group('Contacts', () {
    testWidgets('the first time it explains before it asks', (tester) async {
      await open(tester, status: ContactsStatus.denied);
      await say(tester, 'call Dad');
      expect(
        find.text(
          'To call someone I need to look in your contacts. '
          'They stay on this phone.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(_explainContinue), findsOneWidget);
      expect(contacts.requests, 0, reason: 'asked only after Continue');
      expectServerSilent();
    });

    testWidgets('Continue asks, and Allow goes on to the question', (
      tester,
    ) async {
      await open(tester, status: ContactsStatus.denied);
      await say(tester, 'call Dad');
      await tester.tap(find.byKey(_explainContinue));
      await settleUi(tester);
      expect(contacts.requests, 1);
      expect(find.byKey(_confirmCard), findsOneWidget);
    });

    testWidgets('More opens the sheet that says where names and numbers go, '
        'and that the phone maker may hear a spoken name', (tester) async {
      await open(tester, status: ContactsStatus.denied);
      await say(tester, 'call Dad');
      await tester.tap(find.byKey(_explainMore));
      await settleUi(tester);
      expect(
        find.textContaining('never sent to the Tempo server'),
        findsOneWidget,
      );
      expect(find.textContaining("phone maker's"), findsOneWidget);
      expect(find.textContaining('online'), findsWidgets);
      expect(find.textContaining('you press Call'), findsOneWidget);
      expect(contacts.requests, 0, reason: 'reading is not asking');
      await tester.tap(find.byKey(_sheetClose));
      await settleUi(tester);
      expect(find.textContaining("phone maker's"), findsNothing);
      expect(find.byKey(_explainContinue), findsOneWidget);
    });

    testWidgets('Continue in the sheet asks for Contacts', (tester) async {
      await open(tester, status: ContactsStatus.denied);
      await say(tester, 'call Dad');
      await tester.tap(find.byKey(_explainMore));
      await settleUi(tester);
      await tester.tap(find.byKey(_sheetContinue));
      await settleUi(tester);
      expect(contacts.requests, 1);
      expect(find.byKey(_confirmCard), findsOneWidget);
    });

    testWidgets('after a refusal it says Contacts is off and offers Settings', (
      tester,
    ) async {
      contacts.answer = ContactsStatus.denied;
      await open(tester, status: ContactsStatus.denied);
      await say(tester, 'call Dad');
      await tester.tap(find.byKey(_explainContinue));
      await settleUi(tester);
      expect(
        find.text('Contacts is off. Turn it on in Settings to call people.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(_openSettings));
      await settleUi(tester);
      expect(contacts.settingsOpened, 1);
      expect(find.byKey(_openSettings), findsNothing);
      expectServerSilent();
    });
  });

  group('lines for what goes wrong', () {
    testWidgets('nobody by that name', (tester) async {
      await open(tester);
      await say(tester, 'call Zorblax');
      expect(
        find.text("I couldn't find Zorblax in your contacts."),
        findsOneWidget,
      );
      expect(find.byKey(_confirmCard), findsNothing);
      expectServerSilent();
    });

    testWidgets('no name', (tester) async {
      await open(tester);
      await say(tester, 'call');
      expect(find.text('Who should I call?'), findsOneWidget);
      expect(find.byKey(_cancel), findsOneWidget);
      expectServerSilent();
      await say(tester, 'Dad');
      expect(find.byKey(_confirmCard), findsOneWidget);
      expectServerSilent();
    });

    testWidgets('digits', (tester) async {
      await open(tester);
      await say(tester, 'call 0412 345 678');
      expect(
        find.text('I can only call people in your contacts.'),
        findsOneWidget,
      );
      expectServerSilent();
    });

    testWidgets('a number with codes in it', (tester) async {
      await open(tester);
      await say(tester, 'call Dr Okafor');
      expect(
        find.text(
          "That number has characters the phone treats as codes, so I won't dial it.",
        ),
        findsOneWidget,
      );
      expect(dialer.dialed, isEmpty);
    });

    testWidgets('a phone that cannot place calls', (tester) async {
      dialer.canCall = false;
      await open(tester);
      await say(tester, 'call Dad');
      expect(find.text("This phone can't place calls."), findsOneWidget);
      expect(contacts.reads, 0);
    });

    testWidgets('contacts that cannot be read', (tester) async {
      contacts.readError = StateError('x');
      await open(tester);
      await say(tester, 'call Dad');
      expect(find.text("I couldn't read your contacts."), findsOneWidget);
    });

    testWidgets('the phone app would not open', (tester) async {
      ui.player.playing = true;
      dialer.dialError = StateError('x');
      await open(tester);
      await say(tester, 'call Dad');
      await tester.tap(find.byKey(_confirmCall));
      await settleUi(tester);
      expect(find.text("I couldn't open the phone app."), findsOneWidget);
      expect(find.byKey(_note), findsNothing);
      expect(ui.player.playing, isTrue, reason: 'the music is given back');
    });
  });

  group('the Try asking row', () {
    testWidgets('is a call row that names nobody and puts Call in the box', (
      tester,
    ) async {
      await open(tester);
      expect(find.byKey(_callRow), findsOneWidget);
      expect(find.text('Call someone in my contacts'), findsOneWidget);
      await tester.tap(find.byKey(_callRow));
      await settleUi(tester);
      final box = tester.widget<TextField>(find.byKey(_input));
      expect(box.controller!.text, 'Call ');
      expect(
        ui.backend.requests,
        isEmpty,
        reason: 'it fills, it does not send',
      );
      expect(ui.backend.resolved, isEmpty);
    });

    testWidgets('is hidden while the box is blocked', (tester) async {
      await open(tester);
      ui.network.add(true);
      await settleUi(tester);
      expect(find.byKey(_callRow), findsNothing);
    });
  });

  testWidgets('the other examples are unchanged', (tester) async {
    await open(tester);
    for (var i = 0; i < 4; i++) {
      expect(find.byKey(Key('assistant-example-$i')), findsOneWidget);
    }
  });

  testWidgets('the controller type is the real one', (tester) async {
    await open(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ChatPage)),
    );
    expect(container.read(chatControllerProvider).callPrompt, isNull);
  });
}
