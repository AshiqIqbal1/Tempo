import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:tempo/src/assistant/call_providers.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/device_voice.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';
import 'package:tempo/src/calls/contacts_port.dart';

import '../calls/fake_calls.dart';
import 'fake_playback.dart';
import 'fake_voice.dart';
import 'phone_recognizer.dart';
import 'support.dart';

// Voice mode with the recognizer the phone really has: the real
// SpeechToTextInput and the speech_to_text plugin's Dart side, over a model of
// the plugin's Android half (PhoneRecognizer). The fakes the other voice tests
// use for the recognizer end a listen the moment they are told to; the phone
// does not, and a listen asked for while it still says it is listening is
// turned away and starts nothing.

const _timings = VoiceTimings(
  confirmWait: Duration(seconds: 4),
  quickEnd: Duration(milliseconds: 200),
  retry: Duration(milliseconds: 20),
  retryCap: Duration(milliseconds: 80),
  duckRelease: Duration(milliseconds: 60),
  // These follow the recognizer's own end of turn; the pause tolerance has its
  // tests in speech_input_test.dart and voice_phone_recognizer_test.dart.
  pauseTolerance: Duration.zero,
);

class _Rig {
  _Rig() {
    phone = PhoneRecognizer(
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger,
    )..install();
    input = SpeechToTextInput(
      SpeechToText.withMethodChannel(),
      null,
      const Duration(milliseconds: 60),
    );
    client.autoFinish = true;
    container = ProviderContainer(
      overrides: [
        assistantBackendProvider.overrideWithValue(backend),
        playbackPortProvider.overrideWithValue(player),
        assistantScopeProvider.overrideWithValue('test|ana'),
        // This test is about the question that is asked first.
        assistantStorageProvider.overrideWithValue(
          MemoryAssistantStorage()
            ..writeSettings(const AssistantSettings(placeCallsDirectly: false)),
        ),
        deviceOfflineProvider.overrideWith((ref) => Stream.value(false)),
        speechInputProvider.overrideWithValue(input),
        speechClientProvider.overrideWithValue(client),
        micPermissionProvider.overrideWithValue(FakeMic(MicStatus.granted)),
        voiceAudioProvider.overrideWithValue(audio),
        voiceTimingsProvider.overrideWithValue(_timings),
        contactsPortProvider.overrideWithValue(
          FakeContacts(ContactsStatus.granted, list: phoneBook),
        ),
        dialerPortProvider.overrideWithValue(dialer),
      ],
    );
    container.listen(chatControllerProvider, (_, _) {});
    container.listen(voiceControllerProvider, (_, _) {});
  }

  late final PhoneRecognizer phone;

  /// How many accepted listens have ended, by a final result or an error.
  int _sessionsOver = 0;
  late final SpeechToTextInput input;
  final backend = FakeAssistantBackend();
  final player = FakePlayback();
  final client = FakeSpeechClient();
  final audio = FakeVoiceAudio();
  final dialer = FakeDialer();
  late final ProviderContainer container;

  VoiceController get voice => container.read(voiceControllerProvider.notifier);
  VoiceState get state => container.read(voiceControllerProvider);
  OrbState get orb => state.orb;

  Future<void> settle([int ms = 120]) =>
      Future<void>.delayed(Duration(milliseconds: ms));

  Future<void> open() async {
    await voice.start();
    await settle();
  }

  /// The person says [words] and the phone's recognizer finishes: it hears
  /// them, notes the end of speech (which starts its pauseFor timer, and
  /// keeps the phone listening until that goes off) and sends the final
  /// result.
  ///
  /// A recognizer says nothing more once its session has sent the final
  /// result, until a listen it accepted starts another. So when the app's
  /// listen was turned away, nobody hears the words.
  Future<void> say(String words, {double confidence = 0.9}) async {
    if (phone.listens == _sessionsOver) return settle();
    phone.beginningOfSpeech();
    phone.partial(words, confidence: confidence);
    await settle(10);
    phone.endOfSpeech();
    phone.finalWords(words, confidence: confidence);
    _sessionsOver = phone.listens;
    await settle();
  }

  /// The phone's recognizer fails with [message] in the session it has.
  Future<void> fail(String message) async {
    phone.error(message);
    _sessionsOver = phone.listens;
    await settle(200);
  }

  void dispose() {
    phone.stopsListening();
    container.dispose();
    phone.uninstall();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Rig rig;
  setUp(() => rig = _Rig());
  tearDown(() => rig.dispose());

  test('a sure play request starts the song and the next sentence is '
      'heard', () async {
    rig.backend.resolver = (text) =>
        text == 'play munbe vaa' ? songResolution() : null;
    rig.player.startWith([], isPlaying: false);
    await rig.open();
    expect(rig.phone.listening, isTrue);

    await rig.say('play munbe vaa');
    expect(rig.player.playing, isTrue);
    expect(rig.player.queue.single.id, 7);
    expect(rig.orb, const OrbState(OrbPhase.listening));
    expect(rig.phone.listening, isTrue, reason: 'listening for the next one');

    await rig.say('pause');
    expect(rig.player.playing, isFalse, reason: 'the next sentence was heard');
    expect(rig.orb, const OrbState(OrbPhase.listening));
    expect(rig.phone.listening, isTrue);
  });

  test('a play request the recognizer is unsure of is asked about, and the '
      'yes is heard', () async {
    rig.backend.resolver = (_) => songResolution();
    await rig.open();

    await rig.say('play munbe vaa', confidence: 0.3);
    expect(rig.orb.reason, PauseReason.confirm);
    expect(rig.state.pending, 'play munbe vaa');
    expect(
      rig.phone.listening,
      isTrue,
      reason: 'the phone is listening for the yes',
    );
    expect(
      rig.phone.listens,
      2,
      reason: 'a listen for the yes was started, not turned away',
    );

    await rig.say('yes');
    expect(rig.player.playing, isTrue, reason: 'the yes sent the sentence');
    expect(rig.orb, const OrbState(OrbPhase.listening));
  });

  test('the yes is still waited for once the phone would have let go of the '
      'first listen', () async {
    rig.backend.resolver = (_) => songResolution();
    await rig.open();
    await rig.say('play munbe vaa', confidence: 0.3);
    // The phone's own pauseFor timer for the sentence just heard is 2 s.
    await rig.settle(2300);
    expect(rig.orb.reason, PauseReason.confirm, reason: 'still waiting');
    expect(rig.phone.listening, isTrue);
    await rig.say('yes');
    expect(rig.player.playing, isTrue);
  });

  test('a no to the question throws the sentence away and the next one is '
      'heard', () async {
    rig.backend.resolver = (text) =>
        text == 'play munbe vaa' ? songResolution() : null;
    await rig.open();
    await rig.say('play munbe vaa', confidence: 0.3);
    await rig.say('no');
    expect(rig.player.playing, isFalse);
    expect(rig.orb, const OrbState(OrbPhase.listening));
    expect(rig.phone.listening, isTrue);

    await rig.say('play munbe vaa');
    expect(rig.player.playing, isTrue, reason: 'the next sentence was heard');
  });

  test('the sentence said again after the question is heard as the new '
      'one', () async {
    rig.backend.resolver = (_) => songResolution();
    await rig.open();
    await rig.say('play moon bay', confidence: 0.3);
    await rig.say('play munbe vaa');
    expect(rig.player.playing, isTrue);
    expect(rig.backend.resolved, ['play munbe vaa']);
  });

  test('a question nobody answers is dropped, and the next sentence is '
      'heard', () async {
    rig.backend.resolver = (text) =>
        text == 'play munbe vaa' ? songResolution() : null;
    await rig.open();
    await rig.say('play moon bay', confidence: 0.3);
    await rig.settle(4500);
    expect(rig.orb, const OrbState(OrbPhase.listening));
    expect(rig.state.pending, isNull);
    expect(rig.phone.listening, isTrue);

    await rig.say('play munbe vaa');
    expect(rig.player.playing, isTrue);
  });

  test('a first listen after a reply that fails at once is tried again and '
      'the next sentence is heard', () async {
    rig.backend.resolver = (text) =>
        text == 'play munbe vaa' ? songResolution() : null;
    await rig.open();
    await rig.say('play munbe vaa');
    expect(rig.player.playing, isTrue);

    await rig.fail('error_client');
    expect(rig.orb, const OrbState(OrbPhase.listening));
    expect(rig.phone.listening, isTrue, reason: 'tried again');

    await rig.say('pause');
    expect(rig.player.playing, isFalse);
  });

  test(
    'a first listen after a reply that hears nothing is tried again',
    () async {
      rig.backend.resolver = (text) =>
          text == 'play munbe vaa' ? songResolution() : null;
      await rig.open();
      await rig.say('play munbe vaa');

      await rig.fail('error_no_match');
      expect(rig.orb, const OrbState(OrbPhase.listening));
      expect(rig.phone.listening, isTrue);
      await rig.say('pause');
      expect(rig.player.playing, isFalse);
    },
  );

  test('after the spoken call question it listens for the yes, and the yes '
      'goes on to the dialer', () async {
    await rig.open();
    await rig.say('call Mum');
    expect(rig.orb.reason, PauseReason.call);
    expect(rig.client.spoken.join(' '), contains('Call Mum'));
    expect(rig.phone.listening, isTrue, reason: 'listening for the answer');

    await rig.say('yes');
    expect(rig.dialer.dialed, isNotEmpty, reason: 'the yes placed the call');
  });

  // The phone turns a listen away, silently, while it still counts itself as
  // listening after the last session. The orb showed listening, nothing
  // listened and nothing asked again, so the person could not speak.
  test('a listen the phone turns away right after a reply is asked again and '
      'the next sentence is heard', () async {
    rig.backend.resolver = (text) =>
        text == 'play munbe vaa' ? songResolution() : null;
    await rig.open();

    rig.phone.refuse = 1;
    await rig.say('play munbe vaa');
    expect(rig.player.playing, isTrue);
    expect(rig.phone.refused, 1, reason: 'the first listen was turned away');
    expect(rig.orb, const OrbState(OrbPhase.listening));
    expect(rig.phone.listening, isTrue, reason: 'asked again, not deaf');

    await rig.say('pause');
    expect(rig.player.playing, isFalse, reason: 'the next sentence was heard');
  });

  test(
    'a listen turned away after a spoken reply is asked again too',
    () async {
      rig.backend.resolver = (text) =>
          text == 'play munbe vaa' ? songResolution() : null;
      rig.client.autoFinish = false;
      await rig.open();
      await rig.say('play munbe vaa');
      expect(rig.client.speaking, isTrue);

      rig.phone.refuse = 2;
      rig.client.finish();
      await rig.settle(400);
      expect(rig.orb, const OrbState(OrbPhase.listening));
      expect(rig.phone.listening, isTrue);

      await rig.say('pause');
      expect(rig.player.playing, isFalse);
    },
  );
}
