import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/call_providers.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';
import 'package:tempo/src/calls/call_prompt.dart';
import 'package:tempo/src/calls/contacts_port.dart';

import '../calls/fake_calls.dart';
import '../support/fakes.dart' show trackModel;
import 'fake_playback.dart';
import 'fake_voice.dart';
import 'support.dart';

// Calling a person from voice mode. Every name and number is made up. The
// last line of most flows is the same: the server was never asked anything,
// because a call sentence, and every answer to a question about a call, is
// handled on the phone.

const _timings = VoiceTimings(
  confirmWait: Duration(milliseconds: 80),
  quickEnd: Duration(milliseconds: 200),
  retry: Duration(milliseconds: 20),
  retryCap: Duration(milliseconds: 80),
  duckRelease: Duration(milliseconds: 60),
  recognizerGrab: Duration.zero,
);

// The same, with a long wait for an answer, for a test that must see the
// question still waiting after the recognizer let go.
const _patient = VoiceTimings(
  confirmWait: Duration(milliseconds: 400),
  quickEnd: Duration(milliseconds: 200),
  retry: Duration(milliseconds: 20),
  retryCap: Duration(milliseconds: 80),
  duckRelease: Duration(milliseconds: 60),
  recognizerGrab: Duration.zero,
);

const _asking = OrbState(OrbPhase.paused, reason: PauseReason.call);
const _listening = OrbState(OrbPhase.listening);

const _mumLine = 'Call Mum, mobile?';
const _cancelMum = "Okay, I won't call Mum.";

/// A dialer that notes what voice mode was doing at the moment it opened.
class _Dialer extends FakeDialer {
  _Dialer(this.rig);

  final _Rig rig;
  final playingAtDial = <bool>[];
  final listeningAtDial = <bool>[];
  final audioEndsAtDial = <int>[];

  @override
  Future<void> dial(String number) async {
    playingAtDial.add(rig.player.playing);
    listeningAtDial.add(rig.input.listening);
    audioEndsAtDial.add(rig.audio.ends);
    await super.dial(number);
  }

  final playingAtCall = <bool>[];
  final listeningAtCall = <bool>[];
  final audioEndsAtCall = <int>[];

  @override
  Future<void> callDirect(String number) async {
    playingAtCall.add(rig.player.playing);
    listeningAtCall.add(rig.input.listening);
    audioEndsAtCall.add(rig.audio.ends);
    await super.callDirect(number);
  }
}

class _Rig {
  _Rig({
    ContactsStatus contacts = ContactsStatus.granted,
    AssistantSettings? settings,
    bool direct = false,
    bool phoneAsked = true,
    bool offline = false,
    VoiceTimings timings = _timings,
  }) {
    book = FakeContacts(contacts, list: phoneBook);
    dialer = _Dialer(this);
    final storage = MemoryAssistantStorage();
    // Most of these tests are about the question that is asked first, so
    // direct calls are off unless a test turns them on.
    storage.writeSettings(
      (settings ?? const AssistantSettings()).copyWith(
        placeCallsDirectly: direct,
      ),
    );
    if (phoneAsked) storage.writePhoneAsked();
    client.autoFinish = true;
    container = ProviderContainer(
      overrides: [
        assistantBackendProvider.overrideWithValue(backend),
        playbackPortProvider.overrideWithValue(player),
        assistantScopeProvider.overrideWithValue('test|ana'),
        assistantStorageProvider.overrideWithValue(storage),
        deviceOfflineProvider.overrideWith((ref) => Stream.value(offline)),
        speechInputProvider.overrideWithValue(input),
        speechClientProvider.overrideWithValue(client),
        micPermissionProvider.overrideWithValue(FakeMic(MicStatus.granted)),
        voiceAudioProvider.overrideWithValue(audio),
        voiceTimingsProvider.overrideWithValue(timings),
        contactsPortProvider.overrideWithValue(book),
        dialerPortProvider.overrideWithValue(dialer),
      ],
    );
    container.listen(chatControllerProvider, (_, _) {});
    container.listen(voiceControllerProvider, (_, _) {});
  }

  final backend = FakeAssistantBackend();
  final player = FakePlayback();
  final input = FakeSpeechInput();
  final client = FakeSpeechClient();
  final audio = FakeVoiceAudio();
  late final FakeContacts book;
  late final _Dialer dialer;
  late final ProviderContainer container;

  VoiceController get voice => container.read(voiceControllerProvider.notifier);
  VoiceState get state => container.read(voiceControllerProvider);
  OrbState get orb => state.orb;
  ChatController get chat => container.read(chatControllerProvider.notifier);
  ChatState get chatState => container.read(chatControllerProvider);
  CallPrompt? get prompt => chatState.callPrompt;

  /// Everything the voice said, as one text.
  String get spoken => client.spoken.join(' ');

  Future<void> settle([int ms = 0]) async {
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(
        ms == 0 ? Duration.zero : Duration(milliseconds: ms),
      );
    }
  }

  Future<void> open() async {
    await voice.start();
    await settle();
  }

  /// The person says [text] and the recognizer finishes.
  Future<void> say(String text, {double confidence = 0.9}) async {
    input.say(text, confidence: confidence);
    await settle();
  }

  /// The music was playing when voice mode opened.
  void musicPlaying() => player.startWith([trackModel(1, title: 'A song')]);

  /// What the player was asked, leaving out the volume it was lowered to.
  List<String> get playerCalls =>
      player.calls.where((c) => c != 'setVolume').toList();

  /// The server was not asked a thing: not the command reader, not the
  /// assistant.
  void expectSilent() {
    expect(backend.resolved, isEmpty);
    expect(backend.resolvedVoice, isEmpty);
    expect(backend.requests, isEmpty);
    expect(backend.calls, isEmpty);
    expect(backend.statusCalls, 0);
    expect(backend.consentCalls, 0);
  }

  /// No number was spoken, whole or in part.
  void expectNoDigitsSaid() {
    for (final line in client.spoken) {
      expect(RegExp(r'\d').hasMatch(line), isFalse, reason: line);
    }
  }

  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    container.dispose();
  }
}

void main() {
  late _Rig rig;
  setUp(() => rig = _Rig());
  tearDown(() => rig.dispose());

  group('asking', () {
    test('call Mum is answered on the phone and asked aloud', () async {
      await rig.open();
      await rig.say('call Mum');

      expect(rig.orb, _asking);
      expect(rig.spoken, _mumLine);
      expect(rig.state.call!.ask, VoiceCallAsk.confirm);
      expect(rig.state.call!.words.headline, _mumLine);
      expect(rig.state.call!.words.detail, contains('0400 000 111'));
      expect(rig.prompt, isA<CallConfirm>());
      expect(rig.input.listening, isTrue, reason: 'it listens for the answer');
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
      rig.expectNoDigitsSaid();
    });

    test(
      'the sentence the person said is in the chat, as a spoken one',
      () async {
        await rig.open();
        await rig.say('call Mum');
        final first = rig.chatState.messages.first;
        expect(first.role, ChatRole.user);
        expect(first.text, 'call Mum');
        expect(first.voice, isTrue);
        expect(rig.chatState.messages.last.text, _mumLine);
      },
    );

    test(
      'with spoken replies off it is shown, not said, and still asks',
      () async {
        final r = _Rig(settings: const AssistantSettings(spokenReplies: false));
        addTearDown(r.dispose);
        await r.open();
        await r.say('call Mum');
        expect(r.client.spoken, isEmpty);
        expect(r.orb, _asking);
        expect(r.state.call!.words.headline, _mumLine);
        expect(r.input.listening, isTrue);
      },
    );

    test('it works with no network at all', () async {
      final r = _Rig(offline: true);
      addTearDown(r.dispose);
      await r.open();
      await r.say('call Mum');
      expect(r.orb, _asking);
      await r.say('yes');
      expect(r.dialer.dialed, ['0400000111']);
      r.expectSilent();
    });

    test(
      'a sentence the recognizer was unsure of is one question, not two',
      () async {
        await rig.open();
        await rig.say('call Mum', confidence: 0.4);

        expect(rig.state.pending, isNull, reason: 'no "did I hear that right"');
        expect(rig.orb, _asking);
        expect(rig.spoken, 'I heard "Mum". $_mumLine');
        expect(rig.state.call!.words.headline, 'I heard "Mum". $_mumLine');
        await rig.say('yes');
        expect(rig.dialer.dialed, ['0400000111']);
        rig.expectSilent();
      },
    );

    test(
      'a sentence that is not a call is still asked back when unsure',
      () async {
        await rig.open();
        await rig.say('play something nice', confidence: 0.4);
        expect(rig.orb.reason, PauseReason.confirm);
        expect(rig.state.pending, 'play something nice');
        expect(rig.state.call, isNull);
      },
    );

    test('a guess at the name says what was heard and asks', () async {
      await rig.open();
      await rig.say('call Don');
      expect(rig.orb, _asking);
      expect(
        rig.spoken,
        'I heard "Don". I think you mean Dan Smith, mobile. Call them?',
      );
      rig.expectSilent();
    });
  });

  group('saying yes', () {
    for (final word in ['yes', 'yeah', 'yep', 'go ahead', 'do it', 'call']) {
      test('"$word" opens the phone app with the number filled in', () async {
        final r = _Rig();
        addTearDown(r.dispose);
        await r.open();
        await r.say('call Mum');
        await r.say(word);
        expect(r.dialer.dialed, ['0400000111']);
        r.expectSilent();
      });
    }

    test(
      'the phone app opens, voice mode is closed and the chat says so',
      () async {
        await rig.open();
        await rig.say('call Mum');
        await rig.say('yes');

        expect(rig.dialer.dialed, ['0400000111']);
        expect(rig.state.handedOff, isTrue);
        expect(rig.voice.keepPaused, isTrue);
        expect(rig.input.listening, isFalse);
        expect(rig.audio.ends, 1);
        expect(rig.prompt, isNull);
        final note = rig.chatState.messages.last.actions.single;
        expect(note.label, 'Opened the phone app for Mum');
        expect(note.ok, isTrue);
        rig.expectSilent();
        rig.expectNoDigitsSaid();
      },
    );

    test(
      'the microphone and the audio are let go before the phone app opens',
      () async {
        rig.musicPlaying();
        await rig.open();
        await rig.say('call Mum');
        await rig.say('yes');
        expect(rig.dialer.listeningAtDial, [false]);
        expect(rig.dialer.audioEndsAtDial, [1]);
        expect(
          rig.dialer.playingAtDial,
          [false],
          reason: 'the music is paused before the phone app opens',
        );
      },
    );

    test('a second yes does nothing', () async {
      await rig.open();
      await rig.say('call Mum');
      await rig.say('yes');
      await rig.say('yes');
      expect(rig.dialer.dialed, hasLength(1));
    });

    test(
      'a phone app that will not open leaves the failure in the chat',
      () async {
        rig.dialer.dialError = StateError('no dialer');
        await rig.open();
        await rig.say('call Mum');
        await rig.say('yes');
        expect(rig.dialer.dialed, isEmpty);
        expect(
          rig.chatState.messages.last.text,
          "I couldn't open the phone app.",
        );
        expect(rig.state.handedOff, isTrue, reason: 'voice mode is closed');
        rig.expectSilent();
      },
    );
  });

  group('direct calls on', () {
    _Rig direct({bool allowed = true, bool asked = true}) {
      final r = _Rig(direct: true, phoneAsked: asked);
      r.dialer.callAllowed = allowed;
      addTearDown(r.dispose);
      return r;
    }

    test('call Mum rings at once, with no question', () async {
      final r = direct();
      r.musicPlaying();
      await r.open();
      await r.say('call Mum');

      expect(r.prompt, isNull, reason: 'no question is asked');
      expect(r.dialer.called, ['0400000111']);
      expect(r.dialer.dialed, isEmpty);
      expect(r.state.handedOff, isTrue);
      expect(r.voice.keepPaused, isTrue);
      expect(r.dialer.listeningAtCall, [false]);
      expect(r.dialer.audioEndsAtCall, [1]);
      expect(r.dialer.playingAtCall, [false]);
      final note = r.chatState.messages.last.actions.single;
      expect(note.label, 'Calling Mum');
      r.expectSilent();
      r.expectNoDigitsSaid();
    });

    test('a person asked about by name is called when it is sure', () async {
      final r = direct();
      await r.open();
      await r.say('call Dad');
      expect(r.dialer.called, ['+61400000121']);
      expect(r.prompt, isNull);
    });

    test('a guess is still asked, and a yes then rings', () async {
      final r = direct();
      await r.open();
      await r.say('call Don');
      expect(r.prompt, isA<CallConfirm>());
      expect(r.dialer.called, isEmpty);
      await r.say('yes');
      expect(r.dialer.called, ['0400000151']);
    });

    test(
      'several people are asked which, and the pick rings at once',
      () async {
        final r = direct();
        await r.open();
        await r.say('call John');
        expect(r.prompt, isA<CallChoose>());
        expect(r.dialer.called, isEmpty);
        await r.say('the second one');
        expect(r.prompt, isNull, reason: 'the choice was the answer');
        expect(r.dialer.called, hasLength(1));
        expect(r.dialer.dialed, isEmpty);
        expect(r.state.handedOff, isTrue);
      },
    );

    test('the name said after "who should I call" rings at once', () async {
      final r = direct();
      await r.open();
      await r.say('call');
      expect(r.prompt, isA<CallWho>());
      await r.say('Mum');
      expect(r.dialer.called, ['0400000111']);
      expect(r.state.handedOff, isTrue);
    });

    test('the permission is explained first, once, and a yes asks', () async {
      final r = direct(allowed: false, asked: false);
      r.dialer.permissionAnswer = true;
      await r.open();
      await r.say('call Mum');
      expect(r.prompt, isA<CallPhoneExplain>());
      expect(r.dialer.permissionRequests, 0);
      expect(r.dialer.called, isEmpty);
      expect(r.state.handedOff, isFalse, reason: 'voice mode stays open');
      await r.say('yes');
      expect(r.dialer.permissionRequests, 1);
      expect(r.dialer.called, ['0400000111']);
      expect(r.state.handedOff, isTrue);
      r.expectSilent();
      r.expectNoDigitsSaid();
    });

    test('a refused permission opens the phone app, and says so', () async {
      final r = direct(allowed: false, asked: false);
      r.dialer.permissionAnswer = false;
      await r.open();
      await r.say('call Mum');
      await r.say('yes');
      expect(r.dialer.called, isEmpty);
      expect(r.dialer.dialed, ['0400000111']);
      expect(
        r.chatState.messages.last.actions.single.label,
        "Couldn't place the call directly, opened the phone app for Mum",
      );
    });

    test(
      'once asked, a missing permission opens the phone app at once',
      () async {
        final r = direct(allowed: false, asked: true);
        await r.open();
        await r.say('call Mum');
        expect(r.prompt, isNull);
        expect(r.dialer.permissionRequests, 0);
        expect(r.dialer.dialed, ['0400000111']);
        expect(
          r.chatState.messages.last.actions.single.label,
          "Couldn't place the call directly, opened the phone app for Mum",
        );
      },
    );

    test('a no to the explanation dials nothing', () async {
      final r = direct(allowed: false, asked: false);
      await r.open();
      await r.say('call Mum');
      await r.say('no');
      expect(r.dialer.called, isEmpty);
      expect(r.dialer.dialed, isEmpty);
      expect(r.dialer.permissionRequests, 0);
    });
  });

  group('the music', () {
    test(
      'playing music is paused once, at the hand-off, and never resumed',
      () async {
        rig.musicPlaying();
        await rig.open();
        await rig.say('call Mum');
        expect(rig.player.playing, isTrue, reason: 'asking pauses nothing');
        await rig.say('yes');
        expect(rig.player.playing, isFalse);
        expect(rig.playerCalls, ['pause']);
      },
    );

    test('a no leaves the music alone', () async {
      rig.musicPlaying();
      await rig.open();
      await rig.say('call Mum');
      await rig.say('no');
      expect(rig.player.playing, isTrue);
      expect(rig.playerCalls, isEmpty);
    });

    test('silence leaves the music alone', () async {
      rig.musicPlaying();
      await rig.open();
      await rig.say('call Mum');
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await rig.settle();
      expect(rig.player.playing, isTrue);
      expect(rig.playerCalls, isEmpty);
    });

    test('music that was paused stays paused, nothing is started', () async {
      rig.musicPlaying();
      rig.player.playing = false;
      await rig.open();
      await rig.say('call Mum');
      await rig.say('yes');
      expect(rig.player.playing, isFalse);
      expect(rig.playerCalls, isEmpty);
    });

    test(
      'a simulated pause of the app after the hand-off does not resume it',
      () async {
        rig.musicPlaying();
        await rig.open();
        await rig.say('call Mum');
        await rig.say('yes');
        // The phone app took the screen: the page closes and leaves, and the
        // audio session is let go again.
        await rig.voice.leave();
        await rig.voice.leave();
        await rig.settle();
        expect(rig.player.playing, isFalse);
        expect(rig.playerCalls, ['pause']);
        expect(rig.audio.ends, 1);
      },
    );

    test(
      'the audio changing hands after the hand-off does not start it',
      () async {
        rig.musicPlaying();
        await rig.open();
        await rig.say('call Mum');
        await rig.say('yes');
        rig.audio.takeAudio();
        rig.audio.giveAudioBack();
        rig.audio.takeAudioForGood();
        await rig.settle();
        expect(rig.player.playing, isFalse);
        expect(rig.playerCalls, ['pause']);
      },
    );

    test('the volume it was lowered to is given back', () async {
      rig.musicPlaying();
      await rig.open();
      await rig.say('call Mum');
      await rig.say('yes');
      expect(rig.player.volume, 1);
    });
  });

  group('leaving while the phone app opens', () {
    test(
      'leaving while the dialer is opening still ends in the note',
      () async {
        rig.dialer.dialGate = Completer<void>();
        rig.musicPlaying();
        await rig.open();
        await rig.say('call Mum');
        await rig.say('yes');
        expect(
          rig.dialer.dialed,
          isEmpty,
          reason: 'the dialer is still opening',
        );

        // The app goes to the background as the phone app comes up.
        await rig.voice.leave();
        await rig.settle();
        rig.dialer.dialGate!.complete();
        await rig.settle();

        expect(rig.dialer.dialed, ['0400000111']);
        final note = rig.chatState.messages.last.actions.single;
        expect(note.label, 'Opened the phone app for Mum');
        expect(rig.chatState.busy, isFalse);
        expect(rig.playerCalls, ['pause']);
      },
    );
  });

  group('saying no, or nothing', () {
    test('no cancels, says so, and dials nothing', () async {
      await rig.open();
      await rig.say('call Mum');
      await rig.say('no');

      expect(rig.dialer.dialed, isEmpty);
      expect(rig.prompt, isNull);
      expect(rig.state.call, isNull);
      expect(rig.orb, _listening);
      expect(rig.spoken, '$_mumLine $_cancelMum');
      expect(rig.state.reply, _cancelMum);
      expect(rig.state.handedOff, isFalse);
      rig.expectSilent();
    });

    test('a tap on the orb cancels', () async {
      await rig.open();
      await rig.say('call Mum');
      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.prompt, isNull);
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.orb, _listening);
      expect(rig.state.call, isNull);
    });

    test('eight seconds of silence cancels, quietly', () async {
      await rig.open();
      await rig.say('call Mum');
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await rig.settle();

      expect(rig.prompt, isNull);
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.orb, _listening);
      expect(rig.state.call, isNull);
      expect(rig.state.reply, _cancelMum);
      expect(rig.spoken, _mumLine, reason: 'a silence is not spoken to');
      expect(rig.input.listening, isTrue, reason: 'it listens as before');
      rig.expectSilent();
    });

    test(
      'a recognizer that fails is asked again until the time is up',
      () async {
        final r = _Rig(timings: _patient);
        addTearDown(r.dispose);
        await r.open();
        await r.say('call Mum');
        final listens = r.input.listens;
        r.input.fail();
        await r.settle(1);
        expect(r.prompt, isNotNull, reason: 'still waiting for an answer');
        expect(r.orb, _asking);
        expect(r.input.listens, greaterThan(listens));

        await Future<void>.delayed(const Duration(milliseconds: 600));
        await r.settle();
        expect(r.prompt, isNull);
        expect(r.dialer.dialed, isEmpty);
      },
    );

    test('a listen that hears nothing is asked again too', () async {
      final r = _Rig(timings: _patient);
      addTearDown(r.dispose);
      await r.open();
      await r.say('call Mum');
      r.input.heardNothing();
      await r.settle(1);
      expect(r.orb, _asking);
      expect(r.input.listening, isTrue);
      await r.say('yes');
      expect(r.dialer.dialed, ['0400000111']);
    });
  });

  group('an answer that is not a clear one', () {
    for (final word in ['right', 'okay', 'sure', 'correct']) {
      test(
        '"$word" does not confirm: the question is asked once more',
        () async {
          final r = _Rig();
          addTearDown(r.dispose);
          await r.open();
          await r.say('call Mum');
          await r.say(word);
          expect(r.dialer.dialed, isEmpty);
          expect(r.orb, _asking);
          expect(r.prompt, isNotNull);
          expect(r.spoken, '$_mumLine Sorry, please say yes or no.');
          r.expectSilent();
        },
      );
    }

    test('a yes after the second asking still works', () async {
      await rig.open();
      await rig.say('call Mum');
      await rig.say('okay');
      await rig.say('yes');
      expect(rig.dialer.dialed, ['0400000111']);
    });

    test('a second answer that is not clear drops the call', () async {
      await rig.open();
      await rig.say('call Mum');
      await rig.say('okay');
      await rig.say('sure');
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.prompt, isNull);
      expect(rig.orb, _listening);
      expect(rig.state.reply, _cancelMum);
      rig.expectSilent();
    });

    test('another sentence is not forwarded, it is not an answer', () async {
      await rig.open();
      await rig.say('call Mum');
      await rig.say('play some jazz');
      await rig.say('yes call Dad');
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
    });

    test(
      'after the call is dropped the next sentence goes on as usual',
      () async {
        await rig.open();
        await rig.say('call Mum');
        await rig.say('no');
        await rig.say('play some jazz');
        expect(
          rig.backend.resolved,
          isNotEmpty,
          reason: 'it is an ordinary sentence again',
        );
      },
    );
  });

  group('no one by that name, and other things that end the call', () {
    test('a name nobody has is said, shown, and goes nowhere', () async {
      await rig.open();
      await rig.say('call Zorblax');
      expect(rig.spoken, "I couldn't find Zorblax in your contacts.");
      expect(rig.state.reply, "I couldn't find Zorblax in your contacts.");
      expect(rig.orb, _listening);
      expect(rig.prompt, isNull);
      expect(rig.state.call, isNull);
      rig.expectSilent();
    });

    test('digits are not called', () async {
      await rig.open();
      await rig.say('call 0412 345 678');
      expect(rig.spoken, 'I can only call people in your contacts.');
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
      rig.expectNoDigitsSaid();
    });

    test('a number the phone would treat as a code is refused', () async {
      await rig.open();
      await rig.say('call Dr Okafor');
      expect(
        rig.spoken,
        "That number has characters the phone treats as codes, so I won't dial it.",
      );
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
    });

    test('a phone that cannot call says so before touching Contacts', () async {
      rig.dialer.canCall = false;
      await rig.open();
      await rig.say('call Mum');
      expect(rig.spoken, "This phone can't place calls.");
      expect(rig.book.reads, 0);
      rig.expectSilent();
    });
  });

  group('who to call', () {
    test(
      'a call with no name asks who, and the answer stays on the phone',
      () async {
        await rig.open();
        await rig.say('call');
        expect(rig.spoken, 'Who should I call?');
        expect(rig.orb, _asking);
        expect(rig.state.call!.ask, VoiceCallAsk.who);
        expect(rig.input.listening, isTrue);
        rig.expectSilent();

        await rig.say('Dad');
        expect(rig.prompt, isA<CallConfirm>());
        expect(rig.spoken, 'Who should I call? Call Dad, mobile?');
        expect(rig.orb, _asking);
        rig.expectSilent();

        await rig.say('yes');
        expect(rig.dialer.dialed, ['+61400000121']);
        rig.expectSilent();
      },
    );

    test('a name nobody has is answered on the phone too', () async {
      await rig.open();
      await rig.say('call');
      await rig.say('Zorblax');
      expect(rig.spoken, contains("I couldn't find Zorblax in your contacts."));
      rig.expectSilent();
    });

    test('a whole call sentence in answer is taken as it is', () async {
      await rig.open();
      await rig.say('call');
      await rig.say('call Dad');
      expect(rig.prompt, isA<CallConfirm>());
      rig.expectSilent();
    });

    test('no drops it', () async {
      await rig.open();
      await rig.say('call');
      await rig.say('no');
      expect(rig.spoken, 'Who should I call? Okay.');
      expect(rig.orb, _listening);
      expect(rig.state.call, isNull);
      rig.expectSilent();
    });

    test('silence drops it, and nothing is forwarded', () async {
      await rig.open();
      await rig.say('call');
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await rig.settle();
      expect(rig.orb, _listening);
      expect(rig.state.call, isNull);
      rig.expectSilent();
    });

    test('a tap on the orb drops it', () async {
      await rig.open();
      await rig.say('call');
      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.orb, _listening);
      expect(rig.state.call, isNull);
      await rig.say('play some jazz');
      expect(rig.backend.resolved, isNotEmpty);
    });
  });

  group('several people', () {
    const which =
        'Which John do you mean? John Chen, John Adams or John Baker.';

    test('the names are read out and nothing is dialed', () async {
      await rig.open();
      await rig.say('call John');
      expect(rig.spoken, which);
      expect(rig.orb, _asking);
      expect(rig.state.call!.ask, VoiceCallAsk.choose);
      expect(rig.state.call!.words.detail, contains('John Baker'));
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
      rig.expectNoDigitsSaid();
    });

    test('choosing by place still asks a yes or no before it dials', () async {
      await rig.open();
      await rig.say('call John');
      await rig.say('the second one');
      expect(rig.prompt, isA<CallConfirm>());
      expect(rig.spoken, '$which Call John Adams?');
      expect(rig.orb, _asking);
      expect(rig.dialer.dialed, isEmpty);

      await rig.say('yes');
      expect(rig.dialer.dialed, ['0400000131']);
      rig.expectSilent();
    });

    test('choosing by name works', () async {
      await rig.open();
      await rig.say('call John');
      await rig.say('Chen');
      expect(rig.spoken, endsWith('Call John Chen?'));
      await rig.say('yes');
      expect(rig.dialer.dialed, ['0400000133']);
    });

    test('a yes does not choose anyone', () async {
      await rig.open();
      await rig.say('call John');
      await rig.say('yes');
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.spoken, '$which Sorry, which one?');
      expect(rig.prompt, isA<CallChoose>());
      expect(rig.orb, _asking);
    });

    test('a name that fits two of them asks again', () async {
      await rig.open();
      await rig.say('call John');
      await rig.say('john');
      expect(rig.spoken, endsWith('Sorry, which one?'));
      await rig.say('baker');
      expect(rig.spoken, endsWith('Call John Baker?'));
    });

    test('no cancels it', () async {
      await rig.open();
      await rig.say('call John');
      await rig.say('no');
      expect(rig.prompt, isNull);
      expect(rig.dialer.dialed, isEmpty);
      expect(rig.orb, _listening);
      expect(rig.state.call, isNull);
    });

    test('silence cancels it', () async {
      await rig.open();
      await rig.say('call John');
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await rig.settle();
      expect(rig.prompt, isNull);
      expect(rig.orb, _listening);
      expect(rig.dialer.dialed, isEmpty);
    });

    test('a sentence that is not a choice is not forwarded', () async {
      await rig.open();
      await rig.say('call John');
      await rig.say('play some jazz');
      await rig.say('what time is it');
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
    });
  });

  group('several numbers', () {
    test('a person with a work and a home number is asked which', () async {
      await rig.open();
      await rig.say('call Priya');
      expect(rig.spoken, 'Which number for Priya: work or home?');
      await rig.say('home');
      expect(rig.spoken, endsWith('Call Priya, home?'));
      await rig.say('yes');
      expect(rig.dialer.dialed, ['0400000172']);
      rig.expectSilent();
      rig.expectNoDigitsSaid();
    });

    test(
      'two numbers with one label are said by place, never by digits',
      () async {
        await rig.open();
        await rig.say('call Sam Lee');
        expect(
          rig.spoken,
          'Which number for Sam Lee: the first number or the second number?',
        );
        rig.expectNoDigitsSaid();
        expect(rig.state.call!.words.headline, contains('0161'));
        await rig.say('the second one');
        expect(rig.spoken, endsWith('Call Sam Lee, mobile?'));
        await rig.say('yes');
        expect(rig.dialer.dialed, ['0400000162']);
        rig.expectNoDigitsSaid();
      },
    );

    test('a label said in the sentence is used and not asked', () async {
      await rig.open();
      await rig.say('call Priya on work');
      expect(rig.spoken, 'Call Priya, work?');
    });
  });

  group('Contacts', () {
    test(
      'when it has not been allowed the reason is said first, with the speech note',
      () async {
        final r = _Rig(contacts: ContactsStatus.denied);
        addTearDown(r.dispose);
        await r.open();
        await r.say('call Mum');

        expect(r.spoken, startsWith(callExplainLine));
        expect(r.spoken, contains('online service'));
        expect(r.spoken, endsWith('Say yes to go on.'));
        expect(r.orb, _asking);
        expect(r.state.call!.ask, VoiceCallAsk.explain);
        expect(r.book.requests, 0, reason: 'nothing is asked until the yes');
        r.expectSilent();

        await r.say('yes');
        expect(r.book.requests, 1);
        expect(r.spoken, endsWith(_mumLine));
        expect(r.orb, _asking);
        r.expectSilent();
      },
    );

    test('a no to the reason asks nothing', () async {
      final r = _Rig(contacts: ContactsStatus.denied);
      addTearDown(r.dispose);
      await r.open();
      await r.say('call Mum');
      await r.say('no');
      expect(r.book.requests, 0);
      expect(r.prompt, isNull);
      expect(r.orb, _listening);
    });

    test(
      'a refusal is said, with the button, and is not asked again',
      () async {
        final r = _Rig(contacts: ContactsStatus.denied);
        r.book.answer = ContactsStatus.denied;
        addTearDown(r.dispose);
        await r.open();
        await r.say('call Mum');
        await r.say('yes');

        expect(r.spoken, endsWith(contactsOffLine));
        expect(r.state.call!.ask, VoiceCallAsk.off);
        expect(r.orb, _listening);
        expect(r.prompt, isA<CallContactsOff>());

        await r.voice.openSettings();
        await r.settle();
        expect(r.book.settingsOpened, 1);
        expect(r.prompt, isNull);
        expect(r.state.call, isNull);

        await r.say('call Mum');
        expect(r.book.requests, 1, reason: 'not asked a second time this run');
        expect(r.spoken, endsWith(contactsOffLine));
        r.expectSilent();
      },
    );

    test(
      'contacts that can never be asked go straight to the button',
      () async {
        final r = _Rig(contacts: ContactsStatus.permanentlyDenied);
        addTearDown(r.dispose);
        await r.open();
        await r.say('call Mum');
        expect(r.spoken, contactsOffLine);
        expect(r.state.call!.ask, VoiceCallAsk.off);
        expect(r.book.requests, 0);
      },
    );

    test(
      'a sentence after the button goes on as usual and drops the question',
      () async {
        final r = _Rig(contacts: ContactsStatus.permanentlyDenied);
        addTearDown(r.dispose);
        await r.open();
        await r.say('call Mum');
        expect(r.prompt, isA<CallContactsOff>());
        await r.say('play some jazz');
        expect(r.prompt, isNull);
        expect(r.state.call, isNull);
        expect(r.backend.resolved, isNotEmpty);
        expect(r.spoken, isNot(contains('Sorry')));
      },
    );
  });

  group('leaving', () {
    test(
      'leaving drops a question that waits, and nothing is dialed',
      () async {
        rig.musicPlaying();
        await rig.open();
        await rig.say('call Mum');
        await rig.voice.leave();
        await rig.settle();
        expect(rig.prompt, isNull);
        expect(rig.dialer.dialed, isEmpty);
        expect(rig.playerCalls, isEmpty);
        expect(rig.state.handedOff, isFalse);
        expect(rig.voice.keepPaused, isFalse);
      },
    );

    test('leaving drops a question about who to call', () async {
      await rig.open();
      await rig.say('call');
      await rig.voice.leave();
      await rig.settle();
      expect(rig.dialer.dialed, isEmpty);
    });

    test(
      'a question left over from the chat is dropped when voice mode opens',
      () async {
        await rig.chat.send('call Mum');
        expect(rig.prompt, isA<CallConfirm>());
        await rig.open();
        expect(rig.prompt, isNull);

        // A "yes" that was never a yes to a question the person heard.
        await rig.say('yes');
        expect(rig.dialer.dialed, isEmpty);
      },
    );

    test('another app taking the audio drops the question', () async {
      await rig.open();
      await rig.say('call Mum');
      rig.audio.takeAudioForGood();
      await rig.settle();
      expect(rig.prompt, isNull);
      expect(rig.state.call, isNull);
      expect(rig.orb.reason, PauseReason.audioTaken);
      expect(rig.dialer.dialed, isEmpty);
    });

    test(
      'a question that has been answered is not asked again after leaving',
      () async {
        await rig.open();
        await rig.say('call Mum');
        await rig.say('no');
        await rig.voice.leave();
        await rig.settle();
        expect(rig.dialer.dialed, isEmpty);
        expect(rig.prompt, isNull);
      },
    );
  });

  group('a question that is held while voice mode listens as usual', () {
    test('what is said next is still its answer, and goes nowhere', () async {
      await rig.open();
      await rig.chat.send('call Mum');
      expect(rig.prompt, isA<CallConfirm>());

      await rig.say('play some jazz');
      expect(rig.dialer.dialed, isEmpty);
      rig.expectSilent();
      expect(rig.spoken, 'Sorry, please say yes or no.');
    });
  });

  group('talking over the question', () {
    test(
      'a tap while the question is said goes straight to the answer',
      () async {
        rig.client.autoFinish = false;
        await rig.open();
        rig.input.say('call Mum');
        await rig.settle();
        expect(rig.client.speaking, isTrue);
        expect(rig.prompt, isA<CallConfirm>());

        await rig.voice.onOrbTap();
        await rig.settle();
        expect(rig.orb, _asking);
        expect(rig.input.listening, isTrue);

        await rig.say('yes');
        expect(rig.dialer.dialed, ['0400000111']);
        rig.expectSilent();
      },
    );
  });
}
