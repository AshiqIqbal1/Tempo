import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

import '../support/fakes.dart' show trackModel;
import 'fake_playback.dart';
import 'fake_voice.dart';
import 'support.dart';

// A play request said in voice mode, through the real chat controller, command
// runner and action executor. Only the recognizer, the server, the player and
// the voice are stand-ins.

const _timings = VoiceTimings(
  confirmWait: Duration(milliseconds: 80),
  quickEnd: Duration(milliseconds: 200),
  retry: Duration(milliseconds: 20),
  retryCap: Duration(milliseconds: 80),
  duckRelease: Duration(milliseconds: 60),
  recognizerGrab: Duration.zero,
);

// The same, with the window the app really gives the phone's recognizer to ask
// for the audio when a listen starts.
const _grabTimings = VoiceTimings(
  confirmWait: Duration(milliseconds: 80),
  quickEnd: Duration(milliseconds: 200),
  retry: Duration(milliseconds: 20),
  retryCap: Duration(milliseconds: 80),
  duckRelease: Duration(milliseconds: 60),
);

class _Rig {
  _Rig({bool realFocus = false}) {
    client.autoFinish = true;
    if (realFocus) input.holdFocusWhileListening(audio);
    container = ProviderContainer(
      overrides: [
        assistantBackendProvider.overrideWithValue(backend),
        playbackPortProvider.overrideWithValue(player),
        assistantScopeProvider.overrideWithValue('test|ana'),
        assistantStorageProvider.overrideWithValue(MemoryAssistantStorage()),
        deviceOfflineProvider.overrideWith((ref) => Stream.value(false)),
        speechInputProvider.overrideWithValue(input),
        speechClientProvider.overrideWithValue(client),
        micPermissionProvider.overrideWithValue(FakeMic(MicStatus.granted)),
        voiceAudioProvider.overrideWithValue(audio),
        voiceTimingsProvider.overrideWithValue(
          realFocus ? _grabTimings : _timings,
        ),
        assistantTimingsProvider.overrideWithValue(const AssistantTimings()),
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
  late final ProviderContainer container;

  VoiceController get voice => container.read(voiceControllerProvider.notifier);
  VoiceState get state => container.read(voiceControllerProvider);

  Future<void> settle() async {
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> open() async {
    await voice.start();
    await settle();
  }

  void dispose() => container.dispose();
}

void main() {
  for (final realFocus in [false, true]) {
    group('play said in voice mode (recognizer holds focus: $realFocus)', () {
      late _Rig rig;
      setUp(() => rig = _Rig(realFocus: realFocus));
      tearDown(() => rig.dispose());

      Future<void> expectStartsAndListens() async {
        expect(rig.player.calls, contains('playNow'));
        expect(rig.player.playing, isTrue);
        expect(rig.player.queue.single.id, 7);
        expect(rig.state.orb.phase, OrbPhase.listening);
        expect(rig.input.listening, isTrue);
      }

      test('with nothing queued', () async {
        rig.backend.resolver = (_) => songResolution();
        await rig.open();
        rig.input.say('play munbe vaa');
        await rig.settle();
        await expectStartsAndListens();
      });

      test('while other music plays', () async {
        rig.player.startWith([trackModel(1), trackModel(2)]);
        rig.backend.resolver = (_) => songResolution();
        await rig.open();
        rig.input.say('play munbe vaa');
        await rig.settle();
        await expectStartsAndListens();
      });

      test('while music is paused', () async {
        rig.player.startWith([trackModel(1)], isPlaying: false);
        rig.backend.resolver = (_) => songResolution();
        await rig.open();
        rig.input.say('play munbe vaa');
        await rig.settle();
        await expectStartsAndListens();
      });

      test('after music was stopped and the queue cleared', () async {
        rig.player.startWith([trackModel(1)], isPlaying: false);
        rig.player.queue = [];
        rig.player.index = null;
        rig.backend.resolver = (_) => songResolution();
        await rig.open();
        rig.input.say('play munbe vaa');
        await rig.settle();
        await expectStartsAndListens();
      });

      test('as a later sentence, after an earlier one', () async {
        rig.backend.resolver = (text) =>
            text == 'play munbe vaa' ? songResolution() : null;
        rig.backend.script = (_) => [
          DeltaEvent('Hello.'),
          const DoneEvent(conversationId: 1, turns: 1),
        ];
        await rig.open();
        rig.input.say('hello there');
        await rig.settle();
        expect(rig.state.orb.phase, OrbPhase.listening);
        rig.input.say('play munbe vaa');
        await rig.settle();
        await expectStartsAndListens();
      });

      test('said with the recognizer unsure, then confirmed', () async {
        rig.backend.resolver = (_) => songResolution();
        await rig.open();
        rig.input.say('play munbe vaa', confidence: 0.3);
        await rig.settle();
        expect(rig.state.orb.reason, PauseReason.confirm);
        rig.input.say('yes');
        await rig.settle();
        await expectStartsAndListens();
      });

      test('spoken Playing line is finished by the voice by hand', () async {
        rig.client.autoFinish = false;
        rig.backend.resolver = (_) => songResolution();
        await rig.open();
        rig.input.say('play munbe vaa');
        await rig.settle();
        expect(rig.player.playing, isTrue);
        expect(rig.client.spoken, ['Playing Munbe Vaa']);
        rig.client.finish();
        await rig.settle();
        expect(rig.state.orb.phase, OrbPhase.listening);
        expect(rig.input.listening, isTrue);
      });

      test(
        'a play that names no song goes to the assistant and listens',
        () async {
          rig.backend.script = (_) => [
            DeltaEvent('Which song?'),
            const DoneEvent(conversationId: 1, turns: 1),
          ];
          await rig.open();
          rig.input.say('play');
          await rig.settle();
          expect(rig.backend.requests.single.message, 'play');
          expect(rig.state.orb.phase, OrbPhase.listening);
          expect(rig.input.listening, isTrue);
        },
      );
    });
  }
}
