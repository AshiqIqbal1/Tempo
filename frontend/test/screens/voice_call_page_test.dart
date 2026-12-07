import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/assistant/call_providers.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/calls/contacts_port.dart';
import 'package:tempo/src/views/assistant/voice_orb.dart';
import 'package:tempo/src/views/assistant/voice_page.dart';

import '../assistant/ui_support.dart';
import '../calls/fake_calls.dart';
import '../support/fakes.dart' show trackModel;
import '../support/screen_harness.dart' show host, setPhone;

// Calling from voice mode, as the page shows it. Every name and number is
// made up.

class _Opener extends StatelessWidget {
  const _Opener();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: ElevatedButton(
        key: const Key('open-voice'),
        onPressed: () => Navigator.of(
          context,
          rootNavigator: true,
        ).push(voicePageRoute(context)),
        child: const Text('voice'),
      ),
    ),
  );
}

String? _text(WidgetTester tester, String key) {
  final found = find.byKey(Key(key));
  if (found.evaluate().isEmpty) return null;
  final widget = tester.widget(found);
  if (widget is Text) {
    return widget.textSpan?.toPlainText(includePlaceholders: false) ??
        widget.data;
  }
  return null;
}

void main() {
  late AssistantUi ui;
  late FakeContacts contacts;
  late FakeDialer dialer;

  setUp(() {
    // These tests are about the question that is asked first.
    ui = AssistantUi(
      settings: const AssistantSettings(placeCallsDirectly: false),
    );
    contacts = FakeContacts(ContactsStatus.granted, list: phoneBook);
    dialer = FakeDialer();
  });
  tearDown(() => ui.dispose());

  Future<void> openVoice(WidgetTester tester) async {
    setPhone(tester);
    await tester.pumpWidget(
      host(
        const _Opener(),
        overrides: [
          ...ui.overrides,
          contactsPortProvider.overrideWithValue(contacts),
          dialerPortProvider.overrideWithValue(dialer),
        ],
      ),
    );
    await settleUi(tester);
    await tester.tap(find.byKey(const Key('open-voice')));
    await settleUi(tester, rounds: 12);
  }

  Future<void> say(WidgetTester tester, String text) async {
    ui.input.say(text);
    await settleUi(tester, rounds: 12);
  }

  testWidgets('the question is the main line, with the number under it', (
    tester,
  ) async {
    await openVoice(tester);
    await say(tester, 'call Mum');

    expect(_text(tester, 'voice-headline'), 'Call Mum, mobile?');
    expect(_text(tester, 'voice-sub'), contains('0400 000 111'));
    expect(_text(tester, 'voice-sub'), contains('Say yes'));
    expect(_text(tester, 'voice-hint'), 'Tap the orb to cancel.');
    expect(tester.widget<VoiceOrb>(find.byType(VoiceOrb)).micOff, isFalse);
    expect(ui.client.spoken.join(' '), 'Call Mum, mobile?');
  });

  testWidgets('the answer yes closes the page before the phone app opens', (
    tester,
  ) async {
    ui.player.startWith([trackModel(1, title: 'A song')]);
    await openVoice(tester);
    await say(tester, 'call Mum');
    await say(tester, 'yes');

    expect(dialer.dialed, ['0400000111']);
    expect(find.byType(VoicePage), findsNothing);
    expect(ui.input.listening, isFalse);
    expect(ui.audio.ends, 1);
    expect(ui.player.playing, isFalse);
  });

  testWidgets('the app going to the background after that does not resume the '
      'music', (tester) async {
    ui.player.startWith([trackModel(1, title: 'A song')]);
    await openVoice(tester);
    await say(tester, 'call Mum');
    await say(tester, 'yes');

    // What Android reports as the phone app takes the screen.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await settleUi(tester, rounds: 12);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settleUi(tester, rounds: 12);

    expect(ui.player.playing, isFalse);
    expect(ui.player.calls.where((c) => c != 'setVolume'), ['pause']);
    expect(ui.audio.ends, 1);
    expect(ui.backend.resolved, isEmpty);
    expect(ui.backend.requests, isEmpty);
  });

  testWidgets('locking the phone while the question waits dials nothing', (
    tester,
  ) async {
    ui.player.startWith([trackModel(1, title: 'A song')]);
    await openVoice(tester);
    await say(tester, 'call Mum');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settleUi(tester, rounds: 12);

    expect(find.byType(VoicePage), findsNothing);
    expect(dialer.dialed, isEmpty);
    expect(ui.player.playing, isTrue, reason: 'the music was never touched');
    final chat = ProviderScope.containerOf(
      tester.element(find.byType(_Opener)),
    ).read(chatControllerProvider);
    expect(chat.callPrompt, isNull);
  });

  testWidgets('Contacts off shows the line and the Open settings button', (
    tester,
  ) async {
    contacts = FakeContacts(ContactsStatus.permanentlyDenied, list: phoneBook);
    await openVoice(tester);
    await say(tester, 'call Mum');

    expect(
      _text(tester, 'voice-headline'),
      'Contacts is off. Turn it on in Settings to call people.',
    );
    expect(find.byKey(const Key('voice-open-settings')), findsOneWidget);
    expect(contacts.requests, 0);

    await tester.tap(find.byKey(const Key('voice-open-settings')));
    await settleUi(tester);
    expect(contacts.settingsOpened, 1);
    expect(ui.micPort.settingsOpened, 0, reason: 'not the microphone');
    expect(find.byKey(const Key('voice-open-settings')), findsNothing);
  });

  testWidgets('a tap on the orb cancels the call', (tester) async {
    await openVoice(tester);
    await say(tester, 'call Mum');
    await tester.tap(find.byType(VoiceOrb));
    await settleUi(tester, rounds: 12);

    expect(dialer.dialed, isEmpty);
    expect(find.byType(VoicePage), findsOneWidget);
    // The line that says the call was cancelled is on screen, so the hint says
    // the orb is listening again.
    expect(_text(tester, 'voice-hint'), 'Listening. Say what you want next.');
  });
}
