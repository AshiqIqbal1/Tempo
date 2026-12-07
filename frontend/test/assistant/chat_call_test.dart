import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/assistant/backend.dart';
import 'package:tempo/src/assistant/call_providers.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/history.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/sse.dart';
import 'package:tempo/src/calls/call_prompt.dart';
import 'package:tempo/src/calls/contacts_port.dart';
import 'package:tempo/src/calls/dialer_port.dart';

import '../calls/fake_calls.dart';
import '../support/fakes.dart' show trackModel;
import 'fake_playback.dart';
import 'support.dart';

// Calling a person from the phone's contacts, through the chat controller.
// Every name and number is made up. The point of most of these tests is the
// last line of each flow: the server was never asked anything.

/// A dialer that notes whether the music was already paused when it opened.
class _Dialer extends FakeDialer {
  _Dialer(this.player);

  final FakePlayback player;
  final playingAtDial = <bool>[];

  @override
  Future<void> dial(String number) async {
    playingAtDial.add(player.playing);
    await super.dial(number);
  }
}

class _Rig {
  _Rig({
    ContactsStatus status = ContactsStatus.granted,
    List<ContactEntry>? contacts,
    AssistantBackend? api,
  }) {
    this.contacts = FakeContacts(status, list: contacts ?? phoneBook);
    dialer = _Dialer(player);
    container = ProviderContainer(
      overrides: [
        assistantBackendProvider.overrideWithValue(api ?? backend),
        playbackPortProvider.overrideWithValue(player),
        assistantScopeProvider.overrideWith((ref) => ref.watch(scope)),
        assistantNowProvider.overrideWithValue(() => now),
        deviceOfflineProvider.overrideWith((ref) => network.stream),
        contactsPortProvider.overrideWithValue(this.contacts),
        dialerPortProvider.overrideWithValue(dialer),
        assistantTimingsProvider.overrideWithValue(
          const AssistantTimings(contactsRead: Duration(milliseconds: 80)),
        ),
      ],
    );
    // Most of these tests are about the question that is asked first, so
    // direct calls are off unless a test turns them on.
    unawaited(
      container
          .read(assistantSettingsProvider.notifier)
          .setPlaceCallsDirectly(false),
    );
    container.listen(chatControllerProvider, (_, _) {});
  }

  final backend = FakeAssistantBackend();
  final player = FakePlayback();
  final network = StreamController<bool>.broadcast();
  final scope = StateProvider<String>((ref) => 'test|ana');
  DateTime now = DateTime.utc(2026, 12, 5, 1);
  late final FakeContacts contacts;
  late final _Dialer dialer;
  late final ProviderContainer container;

  ChatController get chat => container.read(chatControllerProvider.notifier);
  ChatState get state => container.read(chatControllerProvider);
  ChatMessage get last => state.messages.last;
  CallPrompt? get prompt => state.callPrompt;

  /// The Call question that is waiting.
  CallConfirm get confirm => state.callPrompt! as CallConfirm;

  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    network.close();
    container.dispose();
  }

  /// The server was not asked a thing: not the command reader, not the
  /// assistant, nothing.
  void expectSilent() {
    expect(backend.resolved, isEmpty);
    expect(backend.resolvedVoice, isEmpty);
    expect(backend.requests, isEmpty);
    expect(backend.calls, isEmpty);
    expect(backend.statusCalls, 0);
    expect(backend.consentCalls, 0);
    expect(backend.openedChats, isEmpty);
  }
}

List<AssistantEvent> _reply(String text) => [
  const StatusEvent(step: 'thinking', text: 'Thinking'),
  DeltaEvent(text),
  const DoneEvent(conversationId: 5, turns: 1),
];

const mumLine = 'Call Mum, mobile?';
const settingsLine = 'Contacts is off. Turn it on in Settings to call people.';
const unclearLine =
    "I didn't catch that, so I've dropped the call. "
    'Say call and a name to try again.';

void main() {
  late _Rig rig;

  setUp(() => rig = _Rig());
  tearDown(() => rig.dispose());

  group('a typed call sentence', () {
    test('shows who will be called and sends nothing', () async {
      final result = await rig.chat.send('call Mum');

      expect(result.end, TurnEnd.callAsk);
      expect(result.reply, mumLine);
      expect(rig.state.messages, hasLength(2));
      expect(rig.state.messages.first.role, ChatRole.user);
      expect(rig.state.messages.first.text, 'call Mum');
      expect(rig.last.role, ChatRole.assistant);
      expect(rig.last.text, mumLine);
      expect(rig.last.finished, isTrue);
      expect(rig.last.error, isNull);

      final p = rig.confirm;
      expect(p.name, 'Mum');
      expect(p.label, 'Mobile');
      expect(p.number, '0400 000 111');
      expect(p.international, isFalse);
      expect(p.guess, isFalse);
      expect(p.messageId, rig.last.id);

      expect(rig.state.busy, isFalse);
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.player.calls, isEmpty);
      rig.expectSilent();
    });

    test('a guess says what was heard and still asks', () async {
      await rig.chat.send('call Don');
      expect(rig.confirm.guess, isTrue);
      expect(rig.confirm.name, 'Dan Smith');
      expect(
        rig.last.text,
        'I heard "Don". I think you mean Dan Smith, mobile. Call them?',
      );
      rig.expectSilent();
    });

    test('a spoken sentence is marked as spoken and goes nowhere', () async {
      final result = await rig.chat.send('call Mum', voice: true);
      expect(result.end, TurnEnd.callAsk);
      expect(rig.state.messages.first.voice, isTrue);
      rig.expectSilent();
    });

    test('works with the phone offline', () async {
      rig.network.add(true);
      await Future<void>.delayed(Duration.zero);
      expect(rig.state.offline, isTrue);
      final result = await rig.chat.send('call Mum');
      expect(result.end, TurnEnd.callAsk);
      expect(rig.state.offline, isTrue);
      rig.expectSilent();
    });

    test('works with the day limit used up', () async {
      rig.backend.script = (_) => [
        const ErrorEvent(
          code: 'quota_exhausted',
          message: "Today's free limit is used up.",
        ),
      ];
      await rig.chat.send('hello');
      expect(rig.state.limit, isNotNull);
      rig.backend.requests.clear();
      rig.backend.calls.clear();
      rig.backend.resolved.clear();
      rig.backend.resolvedVoice.clear();

      final result = await rig.chat.send('call Mum');
      expect(result.end, TurnEnd.callAsk);
      rig.expectSilent();
    });

    test('is read after the on-phone commands, which still win', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      final result = await rig.chat.send('next');
      expect(result.end, TurnEnd.local);
      expect(rig.contacts.statusChecks, 0);
      expect(rig.dialer.placeChecks, 0);
      rig.expectSilent();
    });

    test('a sentence that is not a call goes on as before', () async {
      rig.backend.script = (_) => _reply('Hello.');
      final result = await rig.chat.send('hello there');
      expect(result.end, TurnEnd.done);
      expect(rig.backend.resolved, ['hello there']);
      expect(rig.contacts.statusChecks, 0);
      expect(rig.dialer.placeChecks, 0);
    });

    test('naming a playlist "call it ..." is not a call', () async {
      rig.backend.script = (_) => _reply('Done.');
      await rig.chat.send('call it Road Trip');
      expect(rig.backend.resolved, ['call it Road Trip']);
      expect(rig.contacts.statusChecks, 0);
    });
  });

  group('handing off', () {
    test('the Call button opens the dialer once with the number', () async {
      await rig.chat.send('call Mum');
      final id = rig.confirm.id;
      final result = await rig.chat.confirmCall(id);

      expect(result.end, TurnEnd.callOpened);
      expect(result.reply, 'Opened the phone app for Mum.');
      expect(rig.dialer.dialed, ['0400000111']);
      expect(rig.prompt, isNull);
      expect(rig.state.busy, isFalse);
      expect(rig.last.role, ChatRole.assistant);
      expect(rig.last.text, isEmpty);
      expect(rig.last.actions.single.label, 'Opened the phone app for Mum');
      expect(rig.last.actions.single.ok, isTrue);
      rig.expectSilent();
    });

    test('the note carries no number', () async {
      await rig.chat.send('call Mum');
      await rig.chat.confirmCall(rig.confirm.id);
      for (final m in rig.state.messages) {
        expect(m.text, isNot(contains('0400')));
        for (final a in m.actions) {
          expect(a.label, isNot(contains('0400')));
        }
      }
    });

    test('music that plays is paused just before, and stays paused', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.chat.send('call Mum');
      expect(rig.player.playing, isTrue);
      await rig.chat.confirmCall(rig.confirm.id);

      expect(rig.dialer.playingAtDial, [false]);
      expect(rig.player.playing, isFalse);
      expect(rig.player.calls, ['pause']);
    });

    test('music that is not playing is left alone', () async {
      rig.player.startWith([trackModel(1)], isPlaying: false);
      await rig.chat.send('call Mum');
      await rig.chat.confirmCall(rig.confirm.id);
      expect(rig.player.calls, isEmpty);
      expect(rig.dialer.dialed, hasLength(1));
    });

    test('with no queue there is nothing to pause', () async {
      await rig.chat.send('call Mum');
      await rig.chat.confirmCall(rig.confirm.id);
      expect(rig.player.calls, isEmpty);
    });

    test('cancelling leaves the music alone', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.chat.send('call Mum');
      rig.chat.cancelCall();
      expect(rig.player.playing, isTrue);
      expect(rig.player.calls, isEmpty);
      expect(rig.dialer.dialed, isEmpty);
    });

    test('a dialer that will not open: said, music back, not told', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.dialer.dialError = const DialerUnavailable();
      await rig.chat.send('call Mum');
      final result = await rig.chat.confirmCall(rig.confirm.id);

      expect(result.end, TurnEnd.callEnded);
      expect(result.reply, "I couldn't open the phone app.");
      expect(rig.last.text, "I couldn't open the phone app.");
      expect(rig.prompt, isNull);
      expect(rig.player.playing, isTrue);
      expect(rig.player.calls, ['pause', 'resume']);
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
    });

    test('there is no Undo for a call, and an earlier Undo is gone', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.chat.send('next');
      expect(rig.state.undoableId, isNotNull);
      final earlier = rig.state.undoableId!;

      await rig.chat.send('call Mum');
      await rig.chat.confirmCall(rig.confirm.id);
      expect(rig.state.undoableId, isNull);
      expect(rig.last.actions.single.undone, isFalse);

      // The old Undo would have put the music back on over the call.
      rig.player.calls.clear();
      await rig.chat.undo(earlier);
      expect(rig.player.calls, isNot(contains('restore')));
      expect(rig.player.playing, isFalse);
    });

    test('a hand-off leaves the failures the server will hear alone', () async {
      await rig.chat.send('call Mum');
      await rig.chat.confirmCall(rig.confirm.id);
      rig.backend.script = (_) => _reply('Hi.');
      await rig.chat.send('hello');
      expect(rig.backend.requests.single.failedActions, isEmpty);
    });
  });

  group('placing the call directly', () {
    Future<void> switchOn({bool allowed = true, bool asked = true}) async {
      rig.dialer.callAllowed = allowed;
      if (asked) {
        await rig.container.read(assistantStorageProvider).writePhoneAsked();
      }
      await rig.container
          .read(assistantSettingsProvider.notifier)
          .setPlaceCallsDirectly(true);
    }

    test('with the switch off the dialer opens and the note says so', () async {
      await rig.chat.send('call Mum');
      final result = await rig.chat.confirmCall(rig.confirm.id);
      expect(result.reply, 'Opened the phone app for Mum.');
      expect(rig.dialer.dialed, ['0400000111']);
      expect(rig.dialer.called, isEmpty);
      expect(rig.dialer.permissionRequests, 0);
    });

    test('call Mum rings at once and the note says Calling', () async {
      await switchOn();
      final result = await rig.chat.send('call Mum');
      expect(result.end, TurnEnd.callOpened);
      expect(result.reply, 'Calling Mum.');
      expect(rig.dialer.called, ['0400000111']);
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.last.text, isEmpty);
      expect(rig.last.actions.single.label, 'Calling Mum');
      expect(rig.last.actions.single.ok, isTrue);
      expect(rig.prompt, isNull);
      expect(rig.state.busy, isFalse);
      rig.expectSilent();
    });

    test('the sentence is in the thread, and nothing was asked', () async {
      await switchOn();
      await rig.chat.send('call Mum');
      expect(rig.state.messages.first.role, ChatRole.user);
      expect(rig.state.messages.first.text, 'call Mum');
      expect(rig.state.messages, hasLength(2));
    });

    test('the music pauses first and stays paused', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await switchOn();
      await rig.chat.send('call Mum');
      expect(rig.player.playing, isFalse);
      expect(rig.dialer.called, ['0400000111']);
    });

    test('a guess is asked, and the Call button then places it', () async {
      await switchOn();
      final ask = await rig.chat.send('call Don');
      expect(ask.end, TurnEnd.callAsk);
      expect(rig.dialer.called, isEmpty);
      final result = await rig.chat.confirmCall(rig.confirm.id);
      expect(result.end, TurnEnd.callOpened);
      expect(rig.dialer.called, ['0400000151']);
    });

    test('a typed yes places a call that was asked', () async {
      await switchOn();
      await rig.chat.send('call Don');
      final result = await rig.chat.send('yes');
      expect(result.end, TurnEnd.callOpened);
      expect(rig.dialer.called, ['0400000151']);
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
    });

    test('a card tap places the call', () async {
      await switchOn();
      await rig.chat.send('call John');
      final choose = rig.prompt! as CallChoose;
      final at = choose.options.indexWhere((o) => o.name == 'John Baker');
      final result = await rig.chat.chooseCall(choose.id, at);
      expect(result.end, TurnEnd.callOpened);
      expect(result.reply, 'Calling John Baker.');
      expect(rig.dialer.called, ['0400000132']);
    });

    test('the first call explains the permission, then rings', () async {
      await switchOn(allowed: false, asked: false);
      rig.dialer.permissionAnswer = true;
      final ask = await rig.chat.send('call Mum');
      expect(ask.end, TurnEnd.callAsk);
      expect(ask.reply, phoneExplainLine);
      final p = rig.prompt! as CallPhoneExplain;
      expect(rig.last.text, phoneExplainLine);
      expect(rig.dialer.permissionRequests, 0);
      expect(rig.dialer.called, isEmpty);
      expect(rig.dialer.dialed, isEmpty);
      expect(
        rig.container.read(assistantStorageProvider).readPhoneAsked(),
        isTrue,
      );

      final result = await rig.chat.continuePhone(p.id);
      expect(result.end, TurnEnd.callOpened);
      expect(result.reply, 'Calling Mum.');
      expect(rig.dialer.permissionRequests, 1);
      expect(rig.dialer.called, ['0400000111']);
      expect(rig.prompt, isNull);
      rig.expectSilent();
    });

    test('a typed yes continues the explanation', () async {
      await switchOn(allowed: false, asked: false);
      rig.dialer.permissionAnswer = true;
      await rig.chat.send('call Mum');
      final result = await rig.chat.send('yes');
      expect(result.end, TurnEnd.callOpened);
      expect(rig.dialer.called, ['0400000111']);
      rig.expectSilent();
    });

    test('a refused permission opens the dialer and says so', () async {
      await switchOn(allowed: false, asked: false);
      rig.dialer.permissionAnswer = false;
      await rig.chat.send('call Mum');
      final result = await rig.chat.continuePhone(rig.prompt!.id);
      expect(result.end, TurnEnd.callOpened);
      expect(
        result.reply,
        "I couldn't place the call directly, so I opened the phone app for Mum.",
      );
      expect(rig.dialer.dialed, ['0400000111']);
      expect(rig.dialer.called, isEmpty);
      expect(
        rig.last.actions.single.label,
        "Couldn't place the call directly, opened the phone app for Mum",
      );
    });

    test(
      'Cancel on the explanation dials nothing, and it is not asked again',
      () async {
        await switchOn(allowed: false, asked: false);
        await rig.chat.send('call Mum');
        final result = rig.chat.cancelCall();
        expect(result.end, TurnEnd.callEnded);
        expect(rig.dialer.permissionRequests, 0);
        expect(rig.dialer.dialed, isEmpty);
        expect(rig.dialer.called, isEmpty);
        final again = await rig.chat.send('call Mum');
        expect(again.end, TurnEnd.callOpened, reason: 'asked once only');
        expect(rig.dialer.permissionRequests, 0);
        expect(rig.dialer.dialed, ['0400000111']);
      },
    );

    test('an old explanation card cannot act on a newer question', () async {
      await switchOn(allowed: false, asked: false);
      await rig.chat.send('call Mum');
      final old = rig.prompt!.id;
      rig.chat.cancelCall();
      final result = await rig.chat.continuePhone(old);
      expect(result.end, TurnEnd.rejected);
      expect(rig.dialer.permissionRequests, 0);
    });

    test('a permission taken back opens the dialer and says so', () async {
      await switchOn(allowed: false);
      final result = await rig.chat.send('call Mum');
      expect(result.end, TurnEnd.callOpened);
      expect(
        result.reply,
        "I couldn't place the call directly, so I opened the phone app for Mum.",
      );
      expect(rig.dialer.dialed, ['0400000111']);
      expect(rig.dialer.called, isEmpty);
      expect(
        rig.last.actions.single.label,
        "Couldn't place the call directly, opened the phone app for Mum",
      );
      expect(rig.dialer.permissionRequests, 0, reason: 'asked once, before');
    });

    test('a failed call opens the dialer and says so', () async {
      await switchOn();
      rig.dialer.callError = const DialerUnavailable();
      final result = await rig.chat.send('call Mum');
      expect(result.end, TurnEnd.callOpened);
      expect(result.reply, contains('opened the phone app for Mum'));
      expect(rig.dialer.dialed, ['0400000111']);
    });

    test('an emergency number goes to the dialer', () async {
      final r = _replace(
        rig,
        _Rig(
          contacts: [
            contactEntry('Ambulance', const [
              ContactNumber(number: '000', label: 'Mobile'),
            ]),
          ],
        ),
      );
      rig = r;
      await switchOn(asked: false);
      await rig.chat.send('call Ambulance');
      expect(rig.prompt, isNull);
      expect(
        rig.last.actions.single.label,
        'Opened the phone app for Ambulance',
      );
      expect(rig.dialer.dialed, ['000']);
      expect(rig.dialer.called, isEmpty);
      expect(rig.dialer.permissionRequests, 0);
    });

    test('the note and the thread carry no number', () async {
      await switchOn();
      await rig.chat.send('call Mum');
      for (final m in rig.state.messages) {
        expect(m.text, isNot(contains('0400')));
        for (final a in m.actions) {
          expect(a.label, isNot(contains('0400')));
        }
      }
    });

    test('Ibu is called, and Mama and Amma are never offered', () async {
      final r = _replace(
        rig,
        _Rig(
          contacts: [
            contactEntry('Ibu', const [
              ContactNumber(number: '0400 000 181', label: 'Mobile'),
            ]),
            contactEntry('Amma', const [
              ContactNumber(number: '0400 000 183', label: 'Mobile'),
            ]),
            contactEntry('Mama', const [
              ContactNumber(number: '0400 000 182', label: 'Mobile'),
            ]),
          ],
        ),
      );
      rig = r;
      await switchOn();
      final result = await rig.chat.send('call Ibu');
      expect(result.end, TurnEnd.callOpened);
      expect(result.reply, 'Calling Ibu.');
      expect(rig.dialer.called, ['0400000181']);
      expect(rig.prompt, isNull);
      rig.expectSilent();
    });
  });

  group('nothing happens without a clear yes', () {
    test('Cancel closes the prompt and does nothing else', () async {
      await rig.chat.send('call Mum');
      final result = rig.chat.cancelCall();
      expect(result.end, TurnEnd.callEnded);
      expect(result.reply, "Okay, I won't call Mum.");
      expect(rig.prompt, isNull);
      expect(rig.last.text, "Okay, I won't call Mum.");
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
    });

    test('cancelling with nothing waiting is turned away', () async {
      expect(rig.chat.cancelCall().end, TurnEnd.rejected);
      expect(rig.state.messages, isEmpty);
    });

    for (final yes in ['yes', 'Yes!', 'yeah', 'yep', 'go ahead', 'do it']) {
      test('typing "$yes" confirms', () async {
        await rig.chat.send('call Mum');
        final result = await rig.chat.send(yes);
        expect(result.end, TurnEnd.callOpened);
        expect(rig.dialer.dialed, ['0400000111']);
        expect(rig.prompt, isNull);
        expect(rig.state.messages[2].text, yes);
        expect(rig.last.actions.single.label, 'Opened the phone app for Mum');
        rig.expectSilent();
      });
    }

    test('a spoken yes confirms and is not sent anywhere', () async {
      await rig.chat.send('call Mum', voice: true);
      final result = await rig.chat.send('yes', voice: true);
      expect(result.end, TurnEnd.callOpened);
      expect(rig.dialer.dialed, hasLength(1));
      rig.expectSilent();
    });

    for (final no in ['no', 'No.', 'nope', 'cancel', 'never mind']) {
      test('typing "$no" cancels', () async {
        await rig.chat.send('call Mum');
        final result = await rig.chat.send(no);
        expect(result.end, TurnEnd.callEnded);
        expect(result.reply, "Okay, I won't call Mum.");
        expect(rig.prompt, isNull);
        expect(rig.dialer.dialed, isEmpty);
        expect(rig.player.calls, isEmpty);
        rig.expectSilent();
      });
    }

    for (final vague in ['right', 'okay', 'sure', 'correct', 'mhm']) {
      test(
        '"$vague" is not a yes: nothing dials and nothing is sent',
        () async {
          await rig.chat.send('call Mum');
          final result = await rig.chat.send(vague);
          expect(result.end, TurnEnd.callEnded);
          expect(result.reply, unclearLine);
          expect(rig.last.text, unclearLine);
          expect(rig.dialer.dialed, isEmpty);
          expect(rig.prompt, isNull);
          rig.expectSilent();
        },
      );
    }

    for (final reply in ['no, Dad', 'yes call Mum', 'yes but', 'Mum']) {
      test('"$reply" in answer to Call Mum? stays on the phone', () async {
        await rig.chat.send('call Mum');
        final result = await rig.chat.send(reply);
        expect(result.end, TurnEnd.callEnded);
        expect(result.reply, unclearLine);
        expect(rig.dialer.dialed, isEmpty);
        expect(rig.prompt, isNull);
        rig.expectSilent();
      });
    }

    test('any other message drops the prompt and goes on as usual', () async {
      rig.backend.script = (_) => _reply('Playing.');
      await rig.chat.send('call Mum');
      await rig.chat.send('play something');
      expect(rig.prompt, isNull);
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.backend.resolved, ['play something']);
      expect(rig.backend.requests.single.message, 'play something');
    });

    test('an on-phone command drops the prompt too', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.chat.send('call Mum');
      final old = rig.confirm.id;
      final result = await rig.chat.send('pause');
      expect(result.end, TurnEnd.local);
      expect(rig.prompt, isNull);
      expect((await rig.chat.confirmCall(old)).end, TurnEnd.rejected);
      expect(rig.dialer.dialed, isEmpty);
    });

    test('another call sentence replaces the prompt', () async {
      await rig.chat.send('call Mum');
      final old = rig.confirm.id;
      await rig.chat.send('call Dad');
      expect(rig.confirm.name, 'Dad');
      expect(rig.confirm.id, isNot(old));
      expect((await rig.chat.confirmCall(old)).end, TurnEnd.rejected);
      expect(rig.dialer.dialed, isEmpty);
      await rig.chat.confirmCall(rig.confirm.id);
      expect(rig.dialer.dialed, ['+61400000121']);
      rig.expectSilent();
    });

    test('a prompt that was answered cannot be answered again', () async {
      await rig.chat.send('call Mum');
      final id = rig.confirm.id;
      await rig.chat.confirmCall(id);
      expect((await rig.chat.confirmCall(id)).end, TurnEnd.rejected);
      rig.chat.cancelCall();
      expect(rig.dialer.dialed, hasLength(1));
    });

    test('an id that was never given confirms nothing', () async {
      await rig.chat.send('call Mum');
      expect((await rig.chat.confirmCall(424242)).end, TurnEnd.rejected);
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.prompt, isNotNull);
    });

    test('a double confirm hands off once', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.chat.send('call Mum');
      final id = rig.confirm.id;
      final both = await Future.wait([
        rig.chat.confirmCall(id),
        rig.chat.confirmCall(id),
      ]);
      expect(
        both.map((r) => r.end),
        unorderedEquals([TurnEnd.callOpened, TurnEnd.rejected]),
      );
      expect(rig.dialer.dialed, hasLength(1));
      expect(rig.player.calls, ['pause']);
      expect(rig.state.busy, isFalse);
    });

    test('a button and a typed yes at once hand off once', () async {
      await rig.chat.send('call Mum');
      final id = rig.confirm.id;
      final a = rig.chat.confirmCall(id);
      final b = rig.chat.send('yes');
      await Future.wait([a, b]);
      expect(rig.dialer.dialed, hasLength(1));
    });

    test('a new chat drops the prompt', () async {
      await rig.chat.send('call Mum');
      final id = rig.confirm.id;
      rig.chat.newChat();
      expect(rig.prompt, isNull);
      expect(rig.state.messages, isEmpty);
      expect((await rig.chat.confirmCall(id)).end, TurnEnd.rejected);
      expect(rig.dialer.dialed, isEmpty);
    });

    test('another account or server drops the prompt', () async {
      await rig.chat.send('call Mum');
      final id = rig.confirm.id;
      rig.container.read(rig.scope.notifier).state = 'test|ben';
      expect(rig.prompt, isNull);
      expect(rig.state.messages, isEmpty);
      expect((await rig.chat.confirmCall(id)).end, TurnEnd.rejected);
      expect(rig.dialer.dialed, isEmpty);
    });

    test('an earlier chat opened from History drops the prompt', () async {
      rig.backend.storedChats[3] = const StoredChat(
        id: 3,
        title: 'Gym songs',
        turns: 2,
        messages: [StoredMessage(role: ChatRole.user, text: 'play gym songs')],
      );
      await rig.chat.send('call Mum');
      final id = rig.confirm.id;
      expect(await rig.chat.openChat(3), isTrue);
      expect(rig.prompt, isNull);
      expect((await rig.chat.confirmCall(id)).end, TurnEnd.rejected);
      expect(rig.dialer.dialed, isEmpty);
    });
  });

  group('while it works', () {
    test(
      'a second sentence is turned away while the contacts are read',
      () async {
        rig.contacts.readGate = Completer<void>();
        final first = rig.chat.send('call Mum');
        await Future<void>.delayed(Duration.zero);
        expect(rig.state.busy, isTrue);
        expect((await rig.chat.send('call Dad')).end, TurnEnd.rejected);
        expect((await rig.chat.send('hello')).end, TurnEnd.rejected);
        rig.contacts.readGate!.complete();
        expect((await first).end, TurnEnd.callAsk);
        expect(rig.state.busy, isFalse);
        expect(rig.confirm.name, 'Mum');
        rig.expectSilent();
      },
    );

    test('Stop during the read ends it and dials nothing', () async {
      rig.contacts.readGate = Completer<void>();
      final first = rig.chat.send('call Mum');
      await Future<void>.delayed(Duration.zero);
      rig.chat.cancel();
      expect(rig.state.busy, isFalse);
      rig.contacts.readGate!.complete();
      expect((await first).end, TurnEnd.canceled);
      expect(rig.prompt, isNull);
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.state.busy, isFalse);
      rig.expectSilent();
    });

    test(
      'leaving while the contacts are read dials and shows nothing',
      () async {
        rig.contacts.readGate = Completer<void>();
        final first = rig.chat.send('call Mum');
        await Future<void>.delayed(Duration.zero);
        rig.container.dispose();
        rig.contacts.readGate!.complete();
        expect((await first).end, TurnEnd.canceled);
        expect(rig.dialer.dialed, isEmpty);
      },
    );
  });

  group('no match', () {
    test('says so, offers nothing to dial, and sends nothing', () async {
      final result = await rig.chat.send('call Zorblax');
      expect(result.end, TurnEnd.callEnded);
      expect(result.reply, "I couldn't find Zorblax in your contacts.");
      expect(rig.last.text, "I couldn't find Zorblax in your contacts.");
      expect(rig.prompt, isNull);
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.state.busy, isFalse);
      rig.expectSilent();
    });

    test('"call me maybe" is never forwarded to the assistant', () async {
      rig.backend.script = (_) => _reply('Here is the song.');
      final result = await rig.chat.send('call me maybe');
      expect(result.end, TurnEnd.callEnded);
      expect(rig.prompt, isNull);
      rig.expectSilent();
    });

    test('with no name it asks who and sends nothing', () async {
      final result = await rig.chat.send('call');
      expect(result.end, TurnEnd.callAsk);
      expect(result.reply, 'Who should I call?');
      expect(rig.prompt, isA<CallWho>());
      expect(rig.prompt!.messageId, rig.last.id);
      expect(rig.contacts.statusChecks, 0);
      rig.expectSilent();
    });

    test('the name that follows is matched on the phone, not sent', () async {
      await rig.chat.send('call');
      final result = await rig.chat.send('Mum');
      expect(result.end, TurnEnd.callAsk);
      expect(result.reply, mumLine);
      expect(rig.confirm.name, 'Mum');
      rig.expectSilent();
    });

    test('a label after the name is understood', () async {
      await rig.chat.send('call');
      await rig.chat.send('Mum on work');
      expect(rig.confirm.label, 'Work');
      rig.expectSilent();
    });

    test('a name nobody has is said and not sent', () async {
      await rig.chat.send('call');
      final result = await rig.chat.send('Zorblax');
      expect(result.end, TurnEnd.callEnded);
      expect(result.reply, "I couldn't find Zorblax in your contacts.");
      expect(rig.prompt, isNull);
      rig.expectSilent();
    });

    test('digits after it are refused and not sent', () async {
      await rig.chat.send('call');
      final result = await rig.chat.send('0412 345 678');
      expect(result.reply, 'I can only call people in your contacts.');
      rig.expectSilent();
    });

    test('no cancels it', () async {
      await rig.chat.send('call');
      final result = await rig.chat.send('no');
      expect(result.end, TurnEnd.callEnded);
      expect(result.reply, 'Okay.');
      expect(rig.prompt, isNull);
      rig.expectSilent();
    });

    test('a yes is not a name', () async {
      await rig.chat.send('call');
      final result = await rig.chat.send('yes');
      expect(result.reply, unclearLine);
      expect(rig.prompt, isNull);
      rig.expectSilent();
    });

    for (final said in [
      "hey, it's my mum",
      'play something',
      'what is this song',
    ]) {
      test('"$said" stays on the phone and is never sent', () async {
        rig.backend.script = (_) => _reply('Playing.');
        await rig.chat.send('call');
        final result = await rig.chat.send(said);
        expect(rig.backend.resolved, isEmpty);
        expect(result.end, anyOf(TurnEnd.callAsk, TurnEnd.callEnded));
        expect(rig.last.role, ChatRole.assistant);
        rig.expectSilent();
      });
    }

    test('a call sentence after it starts a new call', () async {
      await rig.chat.send('call');
      await rig.chat.send('call Dad');
      expect(rig.confirm.name, 'Dad');
      rig.expectSilent();
    });

    test('digits are refused and sent nowhere', () async {
      final result = await rig.chat.send('call 0412 345 678');
      expect(result.end, TurnEnd.callEnded);
      expect(result.reply, 'I can only call people in your contacts.');
      expect(rig.contacts.statusChecks, 0);
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
    });
  });

  group('several people and several numbers', () {
    test('several people become choices', () async {
      final result = await rig.chat.send('call John');
      expect(result.end, TurnEnd.callAsk);
      expect(result.reply, 'Which John do you mean?');
      final p = rig.prompt! as CallChoose;
      expect(
        p.options.map((o) => o.name),
        unorderedEquals(['John Adams', 'John Baker', 'John Chen']),
      );
      expect(p.messageId, rig.last.id);
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
    });

    test('a tap on a card hands off to that person', () async {
      await rig.chat.send('call John');
      final p = rig.prompt! as CallChoose;
      final at = p.options.indexWhere((o) => o.name == 'John Baker');
      final result = await rig.chat.chooseCall(p.id, at);
      expect(result.end, TurnEnd.callOpened);
      expect(result.reply, 'Opened the phone app for John Baker.');
      expect(rig.dialer.dialed, ['0400000132']);
      expect(rig.prompt, isNull);
      rig.expectSilent();
    });

    test('a spoken choice still asks yes or no', () async {
      await rig.chat.send('call John', voice: true);
      final p = rig.prompt! as CallChoose;
      final at = p.options.indexWhere((o) => o.name == 'John Adams');
      final asked = await rig.chat.chooseCall(p.id, at, thenConfirm: true);
      expect(asked.end, TurnEnd.callAsk);
      expect(asked.reply, 'Call John Adams?');
      expect(rig.dialer.dialed, isEmpty);
      final done = await rig.chat.send('yes', voice: true);
      expect(done.end, TurnEnd.callOpened);
      expect(rig.dialer.dialed, ['0400000131']);
      rig.expectSilent();
    });

    test('a card that is not there is turned away', () async {
      await rig.chat.send('call John');
      final p = rig.prompt! as CallChoose;
      expect((await rig.chat.chooseCall(p.id, 7)).end, TurnEnd.rejected);
      expect((await rig.chat.chooseCall(p.id + 1, 0)).end, TurnEnd.rejected);
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.prompt, same(p));
    });

    test('a typed yes does not pick anyone and is not sent', () async {
      await rig.chat.send('call John');
      final result = await rig.chat.send('yes');
      expect(result.end, TurnEnd.callEnded);
      expect(result.reply, unclearLine);
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.prompt, isNull);
      rig.expectSilent();
    });

    for (final reply in ['John Baker', 'baker', 'the Baker one']) {
      test('typing "$reply" picks that person on the phone', () async {
        await rig.chat.send('call John');
        final result = await rig.chat.send(reply);
        expect(result.end, TurnEnd.callAsk);
        expect(result.reply, 'Call John Baker?');
        expect(rig.confirm.name, 'John Baker');
        expect(rig.dialer.dialed, isEmpty);
        rig.expectSilent();
        await rig.chat.send('yes');
        expect(rig.dialer.dialed, ['0400000132']);
        rig.expectSilent();
      });
    }

    test('typing a place picks by place', () async {
      await rig.chat.send('call John');
      final first = (rig.prompt! as CallChoose).options.first.name;
      final result = await rig.chat.send('the first one');
      expect(result.end, TurnEnd.callAsk);
      expect(result.reply, 'Call $first?');
      rig.expectSilent();
    });

    test('typing the label picks the number', () async {
      await rig.chat.send('call Priya');
      final result = await rig.chat.send('home');
      expect(result.reply, 'Call Priya, home?');
      rig.expectSilent();
    });

    for (final reply in ['John', 'Zorblax', 'banana split', 'the fifth one']) {
      test('"$reply" fits nobody or everybody: dropped, not sent', () async {
        await rig.chat.send('call John');
        final result = await rig.chat.send(reply);
        expect(result.end, TurnEnd.callEnded);
        expect(result.reply, unclearLine);
        expect(rig.prompt, isNull);
        expect(rig.dialer.dialed, isEmpty);
        rig.expectSilent();
      });
    }

    test('a clear new request drops the choice and goes on', () async {
      rig.backend.script = (_) => _reply('Playing.');
      await rig.chat.send('call John');
      await rig.chat.send('play something');
      expect(rig.prompt, isNull);
      expect(rig.backend.resolved, ['play something']);
    });

    test('a reply to the Settings offer stays on the phone', () async {
      rig = _replace(rig, _Rig(status: ContactsStatus.permanentlyDenied));
      await rig.chat.send('call Mum');
      final result = await rig.chat.send('yes');
      expect(result.end, TurnEnd.callEnded);
      expect(result.reply, unclearLine);
      expect(rig.prompt, isNull);
      rig.expectSilent();
    });

    test('a typed no cancels the choice', () async {
      await rig.chat.send('call John');
      final result = await rig.chat.send('no');
      expect(result.end, TurnEnd.callEnded);
      expect(result.reply, 'Okay.');
      expect(rig.prompt, isNull);
      rig.expectSilent();
    });

    test('several numbers become choices, and a tap dials that one', () async {
      final result = await rig.chat.send('call Priya');
      expect(result.reply, 'Which number for Priya: work or home?');
      final p = rig.prompt! as CallChoose;
      expect(p.forNumbers, isTrue);
      await rig.chat.chooseCall(p.id, 0);
      expect(rig.dialer.dialed, ['0400000171']);
      rig.expectSilent();
    });

    test('the number that was said is the one asked about', () async {
      await rig.chat.send('call Mum on work');
      expect(rig.confirm.label, 'Work');
      expect(rig.confirm.number, '02 5550 0113');
    });
  });

  group('the Contacts permission', () {
    test('first time: explains, asks nothing, sends nothing', () async {
      rig = _replace(rig, _Rig(status: ContactsStatus.denied));
      final result = await rig.chat.send('call Mum');
      expect(result.end, TurnEnd.callAsk);
      expect(
        result.reply,
        'To call someone I need to look in your contacts. '
        'They stay on this phone.',
      );
      expect(rig.prompt, isA<CallExplain>());
      expect(rig.contacts.requests, 0);
      expect(rig.contacts.reads, 0);
      expect(rig.dialer.placeChecks, 1);
      rig.expectSilent();
    });

    test(
      'Continue asks the phone, then carries on with the same call',
      () async {
        rig = _replace(rig, _Rig(status: ContactsStatus.denied));
        await rig.chat.send('call Mum');
        final id = rig.prompt!.id;
        final result = await rig.chat.continueCall(id);
        expect(rig.contacts.requests, 1);
        expect(result.end, TurnEnd.callAsk);
        expect(result.reply, mumLine);
        expect(rig.confirm.name, 'Mum');
        expect(rig.confirm.messageId, rig.last.id);
        rig.expectSilent();
      },
    );

    test('a typed yes on the explanation is Continue', () async {
      rig = _replace(rig, _Rig(status: ContactsStatus.denied));
      await rig.chat.send('call Mum');
      final result = await rig.chat.send('yes');
      expect(rig.contacts.requests, 1);
      expect(result.end, TurnEnd.callAsk);
      expect(rig.prompt, isA<CallConfirm>());
      rig.expectSilent();
    });

    test('a refusal says Contacts is off and offers Settings', () async {
      rig = _replace(rig, _Rig(status: ContactsStatus.denied));
      rig.contacts.answer = ContactsStatus.denied;
      await rig.chat.send('call Mum');
      final result = await rig.chat.continueCall(rig.prompt!.id);
      expect(result.end, TurnEnd.callAsk);
      expect(result.reply, settingsLine);
      expect(rig.prompt, isA<CallContactsOff>());
      expect(rig.container.read(contactsPromptRefusedProvider), isTrue);
      expect(rig.contacts.reads, 0);
      rig.expectSilent();
    });

    test('it is not asked again in the same run', () async {
      rig = _replace(rig, _Rig(status: ContactsStatus.denied));
      rig.contacts.answer = ContactsStatus.denied;
      await rig.chat.send('call Mum');
      await rig.chat.continueCall(rig.prompt!.id);
      final again = await rig.chat.send('call Mum');
      expect(again.end, TurnEnd.callAsk);
      expect(again.reply, settingsLine);
      expect(rig.contacts.requests, 1);
      rig.expectSilent();
    });

    test('permanently denied goes straight to Settings', () async {
      rig = _replace(rig, _Rig(status: ContactsStatus.permanentlyDenied));
      final result = await rig.chat.send('call Mum');
      expect(result.reply, settingsLine);
      expect(rig.prompt, isA<CallContactsOff>());
      expect(rig.contacts.requests, 0);
      expect(rig.contacts.reads, 0);
      rig.expectSilent();
    });

    test('Open settings opens them and closes the offer', () async {
      rig = _replace(rig, _Rig(status: ContactsStatus.permanentlyDenied));
      await rig.chat.send('call Mum');
      final id = rig.prompt!.id;
      expect(await rig.chat.openCallSettings(id), isTrue);
      expect(rig.contacts.settingsOpened, 1);
      expect(rig.prompt, isNull);
      expect(await rig.chat.openCallSettings(id), isFalse);
      expect(rig.contacts.settingsOpened, 1);
    });

    test('a revoke is seen on the next call', () async {
      await rig.chat.send('call Mum');
      expect(rig.prompt, isA<CallConfirm>());
      rig.contacts.current = ContactsStatus.denied;
      final result = await rig.chat.send('call Mum');
      expect(result.end, TurnEnd.callAsk);
      expect(rig.prompt, isA<CallExplain>());
      rig.expectSilent();
    });

    test('Cancel on the explanation asks nothing', () async {
      rig = _replace(rig, _Rig(status: ContactsStatus.denied));
      await rig.chat.send('call Mum');
      final result = await rig.chat.send('no');
      expect(result.end, TurnEnd.callEnded);
      expect(rig.contacts.requests, 0);
      expect(rig.prompt, isNull);
    });

    test('Contacts are read only after the permission, never before', () async {
      rig = _replace(rig, _Rig(status: ContactsStatus.denied));
      await rig.chat.send('call Mum');
      expect(rig.contacts.reads, 0);
      await rig.chat.continueCall(rig.prompt!.id);
      expect(rig.contacts.reads, 1);
    });
  });

  group('errors are said plainly and never reported', () {
    test('no phone app is said before Contacts are touched', () async {
      rig = _replace(rig, _Rig(status: ContactsStatus.denied));
      rig.dialer.canCall = false;
      final result = await rig.chat.send('call Mum');
      expect(result.end, TurnEnd.callEnded);
      expect(result.reply, "This phone can't place calls.");
      expect(rig.contacts.statusChecks, 0);
      expect(rig.contacts.requests, 0);
      expect(rig.contacts.reads, 0);
      rig.expectSilent();
    });

    test('unreadable contacts', () async {
      rig.contacts.readError = const ContactsUnreadable();
      final result = await rig.chat.send('call Mum');
      expect(result.end, TurnEnd.callEnded);
      expect(result.reply, "I couldn't read your contacts.");
      rig.expectSilent();
    });

    test('a number that is a phone code', () async {
      final result = await rig.chat.send('call Dr Okafor');
      expect(result.end, TurnEnd.callEnded);
      expect(
        result.reply,
        "That number has characters the phone treats as codes, so I won't dial it.",
      );
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
    });

    test(
      'a failure of any kind is not in the next request to the server',
      () async {
        // No match, unreadable, no dialer, dialer failing, refused number.
        await rig.chat.send('call Zorblax');
        rig.contacts.readError = const ContactsUnreadable();
        await rig.chat.send('call Mum');
        rig.contacts.readError = null;
        await rig.chat.send('call Dr Okafor');
        rig.dialer.dialError = const DialerUnavailable();
        await rig.chat.send('call Mum');
        await rig.chat.confirmCall(rig.confirm.id);
        rig.dialer.dialError = null;
        rig.dialer.canCall = false;
        await rig.chat.send('call Mum');
        rig.expectSilent();

        rig.backend.script = (_) => _reply('Hi.');
        await rig.chat.send('hello');
        expect(rig.backend.requests, hasLength(1));
        expect(rig.backend.requests.single.failedActions, isEmpty);
        expect(rig.backend.requests.single.message, 'hello');
      },
    );

    test('nothing about a call is in a message with an error on it', () async {
      await rig.chat.send('call Zorblax');
      await rig.chat.send('call Dr Okafor');
      for (final m in rig.state.messages) {
        expect(m.error, isNull);
      }
    });
  });

  group('Open settings and a new call at once', () {
    test('a newer question is not cleared by the old tap', () async {
      rig = _replace(rig, _Rig(status: ContactsStatus.permanentlyDenied));
      await rig.chat.send('call Mum');
      final off = rig.prompt!.id;
      rig.contacts.settingsGate = Completer<void>();
      final tap = rig.chat.openCallSettings(off);
      // The question is gone from the screen as soon as it is tapped.
      expect(rig.prompt, isNull);

      rig.contacts.current = ContactsStatus.granted;
      await rig.chat.send('call Dad');
      final newer = rig.prompt!;
      expect(newer, isA<CallConfirm>());

      rig.contacts.settingsGate!.complete();
      expect(await tap, isTrue);
      expect(rig.prompt, same(newer));
      expect((await rig.chat.confirmCall(newer.id)).end, TurnEnd.callOpened);
      expect(rig.dialer.dialed, ['+61400000121']);
    });

    test('a second tap while Settings open does nothing', () async {
      rig = _replace(rig, _Rig(status: ContactsStatus.permanentlyDenied));
      await rig.chat.send('call Mum');
      final off = rig.prompt!.id;
      rig.contacts.settingsGate = Completer<void>();
      final a = rig.chat.openCallSettings(off);
      final b = rig.chat.openCallSettings(off);
      rig.contacts.settingsGate!.complete();
      expect([await a, await b], [true, false]);
      expect(rig.contacts.settingsOpened, 1);
    });
  });

  group('Stop after the dialer has started to open', () {
    test('the hand-off is still noted and the old Undo still goes', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.chat.send('next');
      final earlier = rig.state.undoableId!;
      await rig.chat.send('call Mum');
      rig.dialer.dialGate = Completer<void>();
      final hand = rig.chat.confirmCall(rig.confirm.id);
      await Future<void>.delayed(Duration.zero);
      rig.chat.cancel();
      expect(rig.state.busy, isFalse);
      rig.dialer.dialGate!.complete();
      await hand;

      expect(rig.dialer.dialed, ['0400000111']);
      expect(rig.last.actions.single.label, 'Opened the phone app for Mum');
      expect(rig.state.undoableId, isNull);
      rig.player.calls.clear();
      await rig.chat.undo(earlier);
      expect(rig.player.calls, isNot(contains('restore')));
    });

    test('a new chat in between leaves the new chat alone', () async {
      await rig.chat.send('call Mum');
      rig.dialer.dialGate = Completer<void>();
      final hand = rig.chat.confirmCall(rig.confirm.id);
      await Future<void>.delayed(Duration.zero);
      rig.chat.newChat();
      rig.dialer.dialGate!.complete();
      await hand;
      expect(rig.state.messages, isEmpty);
    });
  });

  group('retry', () {
    test('with only a call said there is nothing to retry', () async {
      await rig.chat.send('call Mum');
      expect(await rig.chat.retry(), isNull);
      rig.expectSilent();
    });

    test(
      'after a call, retry sends the earlier message and never the call',
      () async {
        rig.backend.script = (_) => _reply('Hi.');
        await rig.chat.send('hello');
        await rig.chat.send('call Mum');
        await rig.chat.send('call Zorblax');
        await rig.chat.retry();
        expect(rig.backend.resolved, ['hello', 'hello']);
        expect(
          rig.backend.requests.map((r) => r.message),
          isNot(contains('call Mum')),
        );
        expect(
          rig.backend.requests.map((r) => r.message),
          everyElement('hello'),
        );
      },
    );
  });

  group('the server cannot start a call', () {
    test(
      'a call action from the server is unsupported and touches nothing',
      () async {
        rig.backend.script = (_) => [
          const StatusEvent(step: 'thinking', text: 'Thinking'),
          const UnknownAction('srv-1', 'call'),
          const DeltaEvent('Calling Mum now.'),
          const DoneEvent(conversationId: 5, turns: 1),
        ];
        final result = await rig.chat.send('what is playing right now');
        expect(result.end, TurnEnd.done);
        expect(rig.dialer.dialed, isEmpty);
        expect(rig.dialer.placeChecks, 0);
        expect(rig.contacts.statusChecks, 0);
        expect(rig.contacts.reads, 0);
        expect(rig.contacts.requests, 0);
        expect(rig.prompt, isNull);
        expect(rig.player.calls, isEmpty);
        expect(rig.last.actions.single.ok, isFalse);

        // The next request says it did not happen, as for any unknown action.
        rig.backend.script = (_) => _reply('Ok.');
        await rig.chat.send('hello');
        final failed = rig.backend.requests.last.failedActions.single;
        expect(failed.type, 'call');
        expect(failed.reason, 'unsupported');
      },
    );

    test('a call action with a number in it is read as unknown too', () {
      final event = parseAssistantEvent(
        const SseFrame(
          'action',
          '{"action_id":"a1","type":"call","number":"0400000111","name":"Mum"}',
        ),
      );
      expect(event, isA<UnknownAction>());
      expect((event! as UnknownAction).type, 'call');
    });
  });

  group('no request of any kind leaves the phone', () {
    test('over a real client, every flow makes no HTTP request', () async {
      final hits = <String>[];
      final client = ApiClient(
        baseUrl: Uri.parse('http://tempo.test:8081'),
        httpClient: MockClient((request) async {
          hits.add('${request.method} ${request.url.path} ${request.body}');
          return http.Response(
            jsonEncode({'error': 'no'}),
            500,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      final r = _Rig(api: AssistantApi(client));
      addTearDown(r.dispose);

      await r.chat.send('call Mum');
      await r.chat.send('yes');
      await r.chat.send('call Zorblax');
      await r.chat.send('call John');
      await r.chat.chooseCall((r.prompt! as CallChoose).id, 2);
      await r.chat.send('call Priya');
      r.chat.cancelCall();
      await r.chat.send('call Dr Okafor');
      await r.chat.send('call');
      await r.chat.send('call 0412 345 678');
      r.contacts.readError = const ContactsUnreadable();
      await r.chat.send('call Dad');
      r.contacts.current = ContactsStatus.denied;
      await r.chat.send('call Dad');

      expect(hits, isEmpty);
    });
  });
}

/// Swaps the rig a test uses for one built with other starting conditions.
_Rig _replace(_Rig old, _Rig next) {
  old.dispose();
  return next;
}
