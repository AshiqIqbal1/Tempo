import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/speech.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/assistant/voice_command.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

import '../support/fakes.dart' show trackModel;
import 'fake_playback.dart';
import 'fake_voice.dart';
import 'support.dart';

class _Rig {
  _Rig({
    MicStatus mic = MicStatus.granted,
    AssistantSettings? settings,
    AssistantTimings assistantTimings = const AssistantTimings(),
    VoiceTimings timings = const VoiceTimings(
      silence: Duration(milliseconds: 80),
      afterMusic: Duration(milliseconds: 40),
      // No window: a loss of the audio is another app's, as in a test that
      // plays the focus by hand.
      recognizerGrab: Duration.zero,
    ),
  }) : micPort = FakeMic(mic) {
    final storage = MemoryAssistantStorage();
    if (settings != null) storage.writeSettings(settings);
    client.autoFinish = true;
    container = ProviderContainer(
      overrides: [
        assistantBackendProvider.overrideWithValue(backend),
        playbackPortProvider.overrideWithValue(player),
        assistantScopeProvider.overrideWithValue('test|ana'),
        assistantStorageProvider.overrideWithValue(storage),
        deviceOfflineProvider.overrideWith((ref) => Stream.value(false)),
        speechInputProvider.overrideWithValue(input),
        speechClientProvider.overrideWithValue(client),
        micPermissionProvider.overrideWithValue(micPort),
        voiceAudioProvider.overrideWithValue(audio),
        voiceTimingsProvider.overrideWithValue(timings),
        assistantTimingsProvider.overrideWithValue(assistantTimings),
      ],
    );
    container.listen(chatControllerProvider, (_, _) {});
    sub = container.listen(voiceControllerProvider, (_, _) {});
  }

  final backend = FakeAssistantBackend();
  final player = FakePlayback();
  final input = FakeSpeechInput();
  final client = FakeSpeechClient();
  final audio = FakeVoiceAudio();
  final FakeMic micPort;
  late final ProviderContainer container;
  late final ProviderSubscription<VoiceState> sub;

  VoiceController get voice => container.read(voiceControllerProvider.notifier);
  VoiceState get state => container.read(voiceControllerProvider);
  OrbPhase get phase => state.orb.phase;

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

  void dispose() => container.dispose();
}

List<AssistantEvent> _reply(
  String text, {
  List<AssistantEvent> before = const [],
}) => [
  ...before,
  DeltaEvent(text),
  const DoneEvent(conversationId: 1, turns: 1),
];

void main() {
  late _Rig rig;
  setUp(() => rig = _Rig());
  tearDown(() => rig.dispose());

  group('the voice', () {
    test('the voice chosen in Settings is the one that speaks', () async {
      final r = _Rig(
        settings: const AssistantSettings(
          voiceName: 'en-au-x-aud-local',
          voiceLocale: 'en-AU',
        ),
      );
      addTearDown(r.dispose);
      await r.open();
      expect(
        r.client.chosen,
        const SpeechVoice(name: 'en-au-x-aud-local', locale: 'en-AU'),
      );
    });

    test('with none chosen the phone keeps its own voice', () async {
      await rig.open();
      expect(rig.client.chosen, isNull);
      expect(rig.client.useVoiceCalls, 1);
    });
  });

  group('opening', () {
    test('listens at once', () async {
      await rig.open();
      expect(rig.phase, OrbPhase.listening);
      expect(rig.input.listens, 1);
      expect(rig.audio.begins, 1);
    });

    test('pauses the music that is playing, and says so', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.open();
      expect(rig.player.playing, isFalse);
      expect(rig.state.musicPaused, isTrue);
    });

    test('leaves silence alone when nothing was playing', () async {
      await rig.open();
      expect(rig.state.musicPaused, isFalse);
      expect(rig.player.calls, isEmpty);
    });

    test(
      'a recognizer the phone does not have leaves the orb paused',
      () async {
        rig.input.canInitialize = false;
        await rig.open();
        expect(rig.phase, OrbPhase.paused);
        expect(rig.state.orb.reason, PauseReason.micOff);
        expect(rig.input.listens, 0);
        expect(rig.state.noRecognizer, isTrue);
        expect(rig.state.opening, isFalse);
      },
    );
  });

  group('hands-free turns', () {
    test(
      'what is said is sent as a voice message, then the reply is spoken',
      () async {
        rig.backend.script = (_) => _reply('Sure. Playing some rock.');
        await rig.open();
        rig.input.say('play some rock');
        await rig.settle();

        expect(rig.backend.requests.single.message, 'play some rock');
        expect(rig.backend.requests.single.voice, isTrue);
        expect(rig.client.spoken, ['Sure.', 'Playing some rock.']);
        expect(rig.state.reply, 'Sure. Playing some rock.');
        expect(rig.phase, OrbPhase.listening, reason: 'the mic reopens');
        expect(rig.input.listens, 2);
      },
    );

    test('goes through thinking and speaking on the way', () async {
      final seen = <OrbPhase>[];
      rig.container.listen(voiceControllerProvider, (prev, next) {
        if (seen.isEmpty || seen.last != next.orb.phase) {
          seen.add(next.orb.phase);
        }
      });
      rig.backend.script = (_) => _reply('Done.');
      await rig.open();
      rig.input.say('hello');
      await rig.settle();
      expect(
        seen,
        containsAllInOrder([
          OrbPhase.thinking,
          OrbPhase.speaking,
          OrbPhase.listening,
        ]),
      );
    });

    test('takes turns with no tap at all', () async {
      rig.backend.script = (_) => _reply('Ok.');
      await rig.open();
      rig.input.say('one');
      await rig.settle();
      rig.input.say('two');
      await rig.settle();
      expect(rig.backend.requests.map((r) => r.message), ['one', 'two']);
      expect(rig.phase, OrbPhase.listening);
    });

    test('shows what is being heard while it is said', () async {
      await rig.open();
      rig.input.partial('play some');
      expect(rig.state.heard, 'play some');
      rig.input.partial('play some rock');
      expect(rig.state.heard, 'play some rock');
    });

    test('the level of the microphone reaches the orb', () async {
      await rig.open();
      rig.input.level(0.7);
      expect(rig.state.level, closeTo(0.7, 1e-9));
    });

    test(
      'speech starts at the first finished sentence, before the reply ends',
      () async {
        await rig.open();
        rig.input.say('hi');
        await rig.settle();
        final call = rig.backend.last;
        await call.say('Sure.');
        await call.say(' Here is');
        expect(rig.client.spoken, [
          'Sure.',
        ], reason: 'spoken while still streaming');
        await call.say(' more.');
        call.emit(const DoneEvent(conversationId: 1, turns: 1));
        await call.finish();
        await rig.settle();
        expect(rig.client.spoken, ['Sure.', 'Here is more.']);
      },
    );

    test('a spoken reply is saved in the chat as text', () async {
      rig.backend.script = (_) => _reply('Hello.');
      await rig.open();
      rig.input.say('hi there');
      await rig.settle();
      final messages = rig.container.read(chatControllerProvider).messages;
      expect(messages.map((m) => m.text), ['hi there', 'Hello.']);
      expect(messages.first.voice, isTrue);
    });

    test('with spoken replies off the reply is shown and not spoken', () async {
      final quiet = _Rig(
        settings: const AssistantSettings(spokenReplies: false),
      );
      addTearDown(quiet.dispose);
      quiet.backend.script = (_) => _reply('Quiet reply.');
      await quiet.open();
      quiet.input.say('hi');
      await quiet.settle();
      expect(quiet.client.spoken, isEmpty);
      expect(quiet.state.reply, 'Quiet reply.');
      expect(quiet.phase, OrbPhase.listening);
    });

    test('a pause said aloud runs on the phone and the loop goes on', () async {
      rig.player.startWith([trackModel(1), trackModel(2)], isPlaying: false);
      await rig.open();
      rig.input.say('next');
      await rig.settle();
      expect(rig.backend.requests, isEmpty);
      expect(rig.player.index, 1);
      expect(rig.phase, OrbPhase.listening);
    });
  });

  group('what was heard', () {
    test('a sure sentence is sent without asking', () async {
      rig.backend.script = (_) => _reply('Ok.');
      await rig.open();
      rig.input.say('play jazz', confidence: 0.95);
      await rig.settle();
      expect(rig.backend.requests, hasLength(1));
      expect(rig.state.pending, isNull);
    });

    test('a recognizer that gives no confidence is trusted', () async {
      rig.backend.script = (_) => _reply('Ok.');
      await rig.open();
      rig.input.say('play jazz', confidence: 0);
      await rig.settle();
      expect(rig.backend.requests, hasLength(1));
    });

    test(
      'an unsure sentence waits for a spoken yes or no, nothing is sent',
      () async {
        await rig.open();
        rig.input.say('play jazz or maybe', confidence: 0.3);
        await rig.settle();
        expect(rig.state.pending, 'play jazz or maybe');
        expect(rig.backend.requests, isEmpty);
        expect(rig.phase, OrbPhase.paused);
        expect(rig.state.orb.reason, PauseReason.confirm);
        expect(rig.input.listens, 2, reason: 'listens for the answer');
      },
    );

    test('yes sends the sentence as it was heard', () async {
      rig.backend.script = (_) => _reply('Ok.');
      await rig.open();
      rig.input.say('play jazz or maybe', confidence: 0.3);
      await rig.settle();
      rig.input.say('yes');
      await rig.settle();
      expect(rig.backend.requests.single.message, 'play jazz or maybe');
      expect(rig.state.pending, isNull);
    });

    test('no throws it away and listens again', () async {
      await rig.open();
      rig.input.say('mumble', confidence: 0.2);
      await rig.settle();
      rig.input.say('no');
      await rig.settle();
      expect(rig.state.pending, isNull);
      expect(rig.phase, OrbPhase.listening);
      expect(rig.input.listens, 3);
      expect(rig.backend.requests, isEmpty);
    });

    test('saying it again sends the new sentence', () async {
      rig.backend.script = (_) => _reply('Ok.');
      await rig.open();
      rig.input.say('play jass', confidence: 0.2);
      await rig.settle();
      rig.input.say('play jazz', confidence: 0.9);
      await rig.settle();
      expect(rig.backend.requests.single.message, 'play jazz');
      expect(rig.state.pending, isNull);
    });

    test('a tap says it again', () async {
      await rig.open();
      rig.input.say('mumble', confidence: 0.2);
      await rig.settle();
      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.state.pending, isNull);
      expect(rig.phase, OrbPhase.listening);
      expect(rig.backend.requests, isEmpty);
    });

    test('no answer leaves the sentence waiting', () async {
      final r = _Rig(
        timings: const VoiceTimings(
          silence: Duration(milliseconds: 60),
          afterMusic: Duration(milliseconds: 40),
          recognizerGrab: Duration.zero,
        ),
      );
      addTearDown(r.dispose);
      await r.open();
      r.input.say('mumble', confidence: 0.2);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(r.state.pending, 'mumble');
      expect(r.phase, OrbPhase.paused);
      expect(r.backend.requests, isEmpty);
    });

    test('empty words are not sent', () async {
      await rig.open();
      rig.input.say('   ');
      await rig.settle();
      expect(rig.backend.requests, isEmpty);
    });
  });

  group('silence', () {
    test('goes still after the silence time and closes the mic', () async {
      await rig.open();
      await rig.settle(10);
      expect(rig.phase, OrbPhase.paused);
      expect(rig.state.orb.reason, PauseReason.silence);
      expect(rig.input.cancels, greaterThan(0));
      expect(rig.input.listening, isFalse);
    });

    test('speaking before the time is up keeps it listening', () async {
      await rig.open();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      rig.input.partial('play');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(rig.phase, OrbPhase.listening);
    });

    test('a tap wakes it', () async {
      await rig.open();
      await rig.settle(10);
      expect(rig.phase, OrbPhase.paused);
      final listens = rig.input.listens;
      await rig.voice.onOrbTap();
      expect(rig.phase, OrbPhase.listening);
      expect(rig.input.listens, listens + 1);
    });

    test(
      'a recognizer that gives up does not restart the silence window',
      () async {
        final r = _Rig(
          timings: const VoiceTimings(
            silence: Duration(milliseconds: 700),
            afterMusic: Duration(milliseconds: 40),
            recognizerGrab: Duration.zero,
          ),
        );
        addTearDown(r.dispose);
        await r.open();
        r.input.heardNothing();
        await Future<void>.delayed(const Duration(milliseconds: 450));
        expect(r.input.listens, 2, reason: 'it listens again');
        expect(r.phase, OrbPhase.listening);

        await Future<void>.delayed(const Duration(milliseconds: 450));
        expect(r.phase, OrbPhase.paused, reason: 'one window from the start');
        expect(r.state.orb.reason, PauseReason.silence);
      },
    );

    test('a result that arrives after the silence pause is ignored', () async {
      await rig.open();
      await rig.settle(10);
      rig.input.say('too late');
      await rig.settle();
      expect(rig.backend.requests, isEmpty);
      expect(rig.phase, OrbPhase.paused);
    });
  });

  group('talking over the voice', () {
    test(
      'a tap while it speaks stops the speech, drops the rest and listens',
      () async {
        rig.client.autoFinish = false;
        await rig.open();
        rig.input.say('tell me about jazz');
        await rig.settle();
        final call = rig.backend.last;
        await call.say('Jazz began in New Orleans. ');
        await call.say('It grew from blues. ');
        await call.say('Many styles followed.');
        await rig.settle();
        expect(rig.phase, OrbPhase.speaking);
        expect(rig.client.spoken, ['Jazz began in New Orleans.']);

        await rig.voice.onOrbTap();
        await rig.settle();

        expect(rig.client.stops, 1);
        expect(call.canceled, isTrue, reason: 'the stream is cancelled');
        expect(rig.phase, OrbPhase.listening);
        expect(rig.client.spoken, [
          'Jazz began in New Orleans.',
        ], reason: 'the unspoken sentences are dropped');
        expect(rig.input.listens, 2);
      },
    );

    test('a tap while it thinks cancels the request', () async {
      await rig.open();
      rig.input.say('something long');
      await rig.settle();
      expect(rig.phase, OrbPhase.thinking);
      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.backend.last.canceled, isTrue);
      expect(rig.phase, OrbPhase.listening);
    });

    test('what the cancelled reply would have said is never spoken', () async {
      rig.client.autoFinish = false;
      await rig.open();
      rig.input.say('go');
      await rig.settle();
      final call = rig.backend.last;
      await call.say('First one. ');
      await rig.voice.onOrbTap();
      await rig.settle();
      call.emit(const DeltaEvent('Late words. '));
      await rig.settle();
      expect(rig.client.spoken, ['First one.']);
    });
  });

  group('the microphone permission', () {
    test(
      'is checked on entry and asked for once when not yet decided',
      () async {
        final r = _Rig(mic: MicStatus.denied);
        addTearDown(r.dispose);
        r.micPort.answer = MicStatus.granted;
        await r.open();
        expect(r.micPort.requests, 1);
        expect(r.phase, OrbPhase.listening);
      },
    );

    test(
      'a refusal leaves a grey orb that says the microphone is off',
      () async {
        final r = _Rig(mic: MicStatus.denied);
        addTearDown(r.dispose);
        r.micPort.answer = MicStatus.denied;
        await r.open();
        expect(r.micPort.requests, 1);
        expect(r.phase, OrbPhase.paused);
        expect(r.state.orb.reason, PauseReason.micOff);
        expect(r.state.noRecognizer, isFalse);
        expect(r.state.opening, isFalse);
        expect(r.state.canOpenSettings, isTrue);
        expect(r.input.listens, 0);
      },
    );

    test('music is left alone when the microphone is not allowed', () async {
      final r = _Rig(mic: MicStatus.denied);
      addTearDown(r.dispose);
      r.micPort.answer = MicStatus.denied;
      r.player.startWith([trackModel(1)]);
      await r.open();
      expect(r.player.playing, isTrue);
    });

    test('"don\'t ask again" is not asked at all', () async {
      final r = _Rig(mic: MicStatus.permanentlyDenied);
      addTearDown(r.dispose);
      await r.open();
      expect(r.micPort.requests, 0);
      expect(r.state.orb.reason, PauseReason.micOff);
    });

    test('a tap on the grey orb checks again and never prompts', () async {
      final r = _Rig(mic: MicStatus.denied);
      addTearDown(r.dispose);
      r.micPort.answer = MicStatus.denied;
      await r.open();
      for (var i = 0; i < 4; i++) {
        await r.voice.onOrbTap();
      }
      expect(r.micPort.requests, 1, reason: 'one prompt, never a loop');
      expect(r.phase, OrbPhase.paused);
    });

    test(
      'after the person allows it in settings, a tap starts listening',
      () async {
        final r = _Rig(mic: MicStatus.denied);
        addTearDown(r.dispose);
        r.micPort.answer = MicStatus.denied;
        await r.open();
        r.micPort.current = MicStatus.granted;
        await r.voice.onOrbTap();
        await r.settle();
        expect(r.phase, OrbPhase.listening);
        expect(r.micPort.requests, 1);
      },
    );

    test('opening voice mode again does not prompt again', () async {
      final r = _Rig(mic: MicStatus.denied);
      addTearDown(r.dispose);
      r.micPort.answer = MicStatus.denied;
      await r.open();
      await r.voice.leave();
      r.container.invalidate(voiceControllerProvider);
      await r.open();
      expect(r.micPort.requests, 1);
    });

    test('Open settings goes to the phone settings', () async {
      final r = _Rig(mic: MicStatus.permanentlyDenied);
      addTearDown(r.dispose);
      await r.open();
      await r.voice.openMicSettings();
      expect(r.micPort.settingsOpened, 1);
    });
  });

  group('the music', () {
    test(
      'comes back on leaving when it was playing and nothing new started',
      () async {
        rig.player.startWith([trackModel(1), trackModel(2)]);
        await rig.open();
        expect(rig.player.playing, isFalse);
        await rig.voice.leave();
        expect(rig.player.playing, isTrue);
      },
    );

    test('stays off when it was not playing before', () async {
      rig.player.startWith([trackModel(1)], isPlaying: false);
      await rig.open();
      await rig.voice.leave();
      expect(rig.player.playing, isFalse);
    });

    test(
      'is not touched on leaving if the assistant started something',
      () async {
        rig.player.startWith([trackModel(1), trackModel(2)]);
        rig.backend.script = (_) => _reply(
          'Playing rock.',
          before: [
            PlayAction('a1', tracks: [card(7), card(8)]),
          ],
        );
        await rig.open();
        rig.input.say('play some rock');
        await rig.settle(5);
        expect(rig.player.queue.map((t) => t.id), [7, 8]);
        final calls = rig.player.calls.length;
        await rig.voice.leave();
        expect(rig.player.queue.map((t) => t.id), [7, 8]);
        expect(
          rig.player.calls.length,
          calls,
          reason: 'no resume over the new music',
        );
        expect(rig.player.playing, isTrue);
      },
    );

    test(
      'voice mode closes by itself shortly after the assistant starts music',
      () async {
        rig.backend.script = (_) => _reply(
          'Playing rock.',
          before: [
            PlayAction('a1', tracks: [card(7)]),
          ],
        );
        await rig.open();
        rig.input.say('play some rock');
        await rig.settle(5);
        expect(rig.state.closing, isTrue);
        expect(rig.client.spoken, [
          'Playing rock.',
        ], reason: 'it says so first');
        expect(
          rig.input.listening,
          isFalse,
          reason: 'the mic stays shut over the music',
        );
      },
    );

    test('closing waits until the reply has been spoken', () async {
      rig.client.autoFinish = false;
      rig.backend.script = (_) => _reply(
        'Playing rock.',
        before: [
          PlayAction('a1', tracks: [card(7)]),
        ],
      );
      await rig.open();
      rig.input.say('play some rock');
      await rig.settle(5);
      expect(rig.state.closing, isFalse, reason: 'still speaking');
      rig.client.finish();
      await rig.settle(5);
      expect(rig.state.closing, isTrue);
    });

    group('with Close voice mode after music starts', () {
      List<AssistantEvent> playRock(Object? _) => _reply(
        'Playing rock.',
        before: [
          PlayAction('a1', tracks: [card(7)]),
        ],
      );

      test('on, it still closes after the music timing', () async {
        final r = _Rig(
          settings: const AssistantSettings(closeAfterMusic: true),
        );
        addTearDown(r.dispose);
        r.backend.script = playRock;
        await r.open();
        r.input.say('play some rock');
        await r.settle(5);
        expect(r.state.closing, isTrue);
      });

      test(
        'off, it does not close, and waits paused with the mic shut',
        () async {
          final r = _Rig(
            settings: const AssistantSettings(closeAfterMusic: false),
          );
          addTearDown(r.dispose);
          r.backend.script = playRock;
          await r.open();
          r.input.say('play some rock');
          await r.settle(5);
          await Future<void>.delayed(const Duration(milliseconds: 200));

          expect(r.state.closing, isFalse);
          expect(r.client.spoken, [
            'Playing rock.',
          ], reason: 'it says so first');
          expect(r.player.queue.map((t) => t.id), [7]);
          expect(r.phase, OrbPhase.paused);
          expect(r.state.orb.reason, PauseReason.silence);
          expect(r.input.listening, isFalse, reason: 'the mic stays shut');
        },
      );

      test('off, a tap on the orb wakes it as it does today', () async {
        final r = _Rig(
          settings: const AssistantSettings(closeAfterMusic: false),
        );
        addTearDown(r.dispose);
        r.backend.script = playRock;
        await r.open();
        r.input.say('play some rock');
        await r.settle(5);
        expect(r.phase, OrbPhase.paused);
        final listens = r.input.listens;

        await r.voice.onOrbTap();

        expect(r.phase, OrbPhase.listening);
        expect(r.input.listens, listens + 1);
        expect(r.state.closing, isFalse);
      });

      test(
        'off, a command that starts music does not close it either',
        () async {
          final r = _Rig(
            settings: const AssistantSettings(closeAfterMusic: false),
          );
          addTearDown(r.dispose);
          r.backend.resolver = (_) => songResolution();
          await r.open();
          r.input.say('play munbe vaa');
          await r.settle();
          expect(
            r.container.read(chatControllerProvider).undoableId,
            'voice-1',
            reason: 'Undo is still there, in the chat',
          );

          await Future<void>.delayed(const Duration(milliseconds: 450));
          expect(r.state.closing, isFalse);
          expect(r.phase, OrbPhase.paused);
        },
      );

      test(
        'is read when the music starts, so a change counts at once',
        () async {
          final r = _Rig();
          addTearDown(r.dispose);
          r.backend.script = playRock;
          await r.open();
          await r.container
              .read(assistantSettingsProvider.notifier)
              .setCloseAfterMusic(false);
          r.input.say('play some rock');
          await r.settle(5);
          expect(r.state.closing, isFalse);
        },
      );
    });
  });

  group('when the audio is taken', () {
    test(
      'speech stops, the request is cancelled and the mic stays shut',
      () async {
        rig.client.autoFinish = false;
        await rig.open();
        rig.input.say('hi');
        await rig.settle();
        final call = rig.backend.last;
        await call.say('Hello there. ');
        await rig.settle();
        rig.audio.takeAudio();
        await rig.settle();

        expect(rig.client.stops, 1);
        expect(call.canceled, isTrue);
        expect(rig.phase, OrbPhase.paused);
        expect(rig.state.orb.reason, PauseReason.audioTaken);
        final listens = rig.input.listens;
        await rig.settle(5);
        expect(rig.input.listens, listens, reason: 'never reopens by itself');
      },
    );

    test('while listening it closes the mic', () async {
      await rig.open();
      rig.audio.takeAudio();
      await rig.settle();
      expect(rig.input.listening, isFalse);
      expect(rig.phase, OrbPhase.paused);
    });

    test('a tap starts it again', () async {
      await rig.open();
      rig.audio.takeAudio();
      await rig.settle();
      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.phase, OrbPhase.listening);
      expect(rig.audio.begins, 2);
    });
  });

  // The phone's own recognizer asks for the audio focus when it starts to
  // listen and keeps it until the listen ends. The audio session reports that
  // as a loss, which is not another app. Measured on a Samsung A15 on Android
  // 16: the recognizer service asked for the focus 40 to 125 ms after the
  // listen began.
  group('when the phone recognizer takes the audio itself', () {
    _Rig phone() {
      final r = _Rig(
        timings: const VoiceTimings(
          silence: Duration(seconds: 5),
          afterMusic: Duration(milliseconds: 40),
          recognizerGrab: Duration(milliseconds: 150),
          focusReturn: Duration(milliseconds: 150),
        ),
      );
      addTearDown(r.dispose);
      return r;
    }

    test('opening voice mode keeps listening', () async {
      final r = phone();
      r.input.holdFocusWhileListening(r.audio);
      await r.open();
      await r.settle(2);

      expect(r.phase, OrbPhase.listening);
      expect(r.input.cancels, 0, reason: 'the listen is not given up');
      expect(r.input.listening, isTrue);
    });

    test(
      'every turn goes through with it taking the audio each time',
      () async {
        final r = phone();
        r.input.holdFocusWhileListening(r.audio);
        r.backend.script = (_) => _reply('Sure. Here you go.');
        await r.open();
        r.input.say('play something');
        await r.settle(2);

        expect(r.backend.requests.single.message, 'play something');
        expect(r.client.spoken, ['Sure.', 'Here you go.']);
        expect(r.phase, OrbPhase.listening, reason: 'listens again');
        expect(r.input.listens, 2);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(r.phase, OrbPhase.listening, reason: 'nothing pauses it later');
      },
    );

    test('the same loss after that moment is another app', () async {
      final r = phone();
      r.input.holdFocusWhileListening(r.audio);
      await r.open();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      r.audio.takeAudio();
      await r.settle();

      expect(r.phase, OrbPhase.paused);
      expect(r.state.orb.reason, PauseReason.audioTaken);
    });

    test('a loss that is not given back once the listen is over is '
        'another app', () async {
      final r = phone();
      await r.open();
      r.audio.takeAudio();
      await r.settle();
      expect(r.phase, OrbPhase.listening, reason: 'put down to the recognizer');

      r.input.heardNothing();
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(r.phase, OrbPhase.paused);
      expect(r.state.orb.reason, PauseReason.audioTaken);
    });

    test('a loss that is given back once the listen is over is not', () async {
      final r = phone();
      await r.open();
      r.audio.takeAudio();
      await r.settle();
      r.input.heardNothing();
      r.audio.giveAudioBack();
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(r.state.orb.reason, isNot(PauseReason.audioTaken));
    });

    test('another app that takes the audio for good pauses at once', () async {
      final r = phone();
      await r.open();
      r.audio.takeAudioForGood();
      await r.settle();

      expect(r.phase, OrbPhase.paused);
      expect(r.state.orb.reason, PauseReason.audioTaken);
    });
  });

  group('when a turn fails', () {
    test('the orb pauses and the reason is the caption', () async {
      rig.backend.script = (_) => [
        const ErrorEvent(
          code: 'model_unavailable',
          message: 'The assistant is unavailable right now.',
          retryable: true,
        ),
      ];
      await rig.open();
      rig.input.say('hi');
      await rig.settle();
      expect(rig.phase, OrbPhase.paused);
      expect(rig.state.orb.reason, PauseReason.error);
      expect(rig.state.reply, 'The assistant is unavailable right now.');
      expect(rig.client.spoken, isEmpty);
    });

    test('offline free text is refused with the reason, not sent', () async {
      rig.container.read(chatControllerProvider.notifier);
      rig.backend.chatError = NetworkException(Uri.parse('http://x'));
      await rig.open();
      rig.input.say('play rock');
      await rig.settle();
      expect(rig.phase, OrbPhase.paused);
      expect(rig.state.reply, contains('server'));
    });
  });

  group('leaving', () {
    test(
      'stops everything: speech, request, recognizer and audio session',
      () async {
        rig.client.autoFinish = false;
        await rig.open();
        rig.input.say('hi');
        await rig.settle();
        final call = rig.backend.last;
        await call.say('Speaking now. ');
        await rig.settle();
        await rig.voice.leave();
        expect(rig.client.stops, 1);
        expect(call.canceled, isTrue);
        expect(rig.input.cancels, greaterThan(0));
        expect(rig.audio.ends, 1);
      },
    );

    test('is safe to do twice', () async {
      await rig.open();
      await rig.voice.leave();
      await rig.voice.leave();
      expect(rig.audio.ends, 1);
    });

    test('nothing listens after it', () async {
      await rig.open();
      await rig.voice.leave();
      final listens = rig.input.listens;
      rig.input.say('late');
      await rig.settle();
      expect(rig.input.listens, listens);
      expect(rig.backend.requests, isEmpty);
    });
  });

  group('a command the server reads', () {
    test('the choice is said first, then the music starts', () async {
      rig.client.autoFinish = false;
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.say('play munbe vaa');
      await rig.settle();

      expect(rig.backend.requests, isEmpty, reason: 'no assistant');
      expect(rig.client.spoken, ['Playing Munbe Vaa by A. R. Rahman.']);
      expect(rig.player.queue, isEmpty, reason: 'still being said');
      expect(rig.state.reply, 'Playing Munbe Vaa by A. R. Rahman.');
      expect(rig.state.heard, 'play munbe vaa');

      rig.client.finish();
      await rig.settle();
      expect(rig.player.queue.map((t) => t.id), [7]);
      expect(rig.player.playing, isTrue);
    });

    test('a guess is said as a guess', () async {
      rig.backend.resolver = (_) =>
          songResolution(confident: false, confidence: 72);
      await rig.open();
      rig.input.say('play moonbay vaa');
      await rig.settle();

      expect(rig.client.spoken, [
        'I think you meant Munbe Vaa by A. R. Rahman. Playing it.',
      ]);
      expect(rig.player.queue.map((t) => t.id), [7]);
    });

    test('with spoken replies off it is shown and not said', () async {
      final r = _Rig(settings: const AssistantSettings(spokenReplies: false));
      addTearDown(r.dispose);
      r.backend.resolver = (_) => songResolution();
      await r.open();
      r.input.say('play munbe vaa');
      await r.settle();

      expect(r.client.spoken, isEmpty);
      expect(r.state.reply, 'Playing Munbe Vaa by A. R. Rahman.');
      expect(r.player.queue.map((t) => t.id), [7]);
    });

    test(
      'voice mode says so, then closes and leaves Undo to the chat',
      () async {
        rig.backend.resolver = (_) => songResolution();
        await rig.open();
        rig.input.say('play munbe vaa');
        await rig.settle();

        expect(rig.state.willClose, isTrue);
        expect(rig.state.upFirst?.id, 7);
        expect(rig.input.listening, isFalse, reason: 'the mic stays shut');
        expect(
          rig.container.read(chatControllerProvider).undoableId,
          'voice-1',
          reason: 'the chat has the Undo',
        );

        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(rig.state.closing, isTrue);
      },
    );

    test('a tap while it waits to close keeps voice mode open', () async {
      final r = _Rig(
        timings: const VoiceTimings(
          silence: Duration(seconds: 5),
          afterMusic: Duration(milliseconds: 300),
          recognizerGrab: Duration.zero,
        ),
      );
      addTearDown(r.dispose);
      r.backend.resolver = (_) => songResolution();
      await r.open();
      r.input.say('play munbe vaa');
      await r.settle();
      expect(r.state.willClose, isTrue);

      await r.voice.onOrbTap();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(r.state.willClose, isFalse);
      expect(r.state.closing, isFalse);
      expect(r.phase, OrbPhase.listening);
    });

    test('a command that does not start music keeps listening', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.backend.resolver = (_) => const VoiceResolution(
        action: VoiceAction.clearQueue,
        confident: true,
        confidence: 100,
      );
      await rig.open();
      rig.input.say('clear the queue');
      await rig.settle();

      expect(rig.client.spoken, ['Cleared the queue.']);
      expect(rig.player.queue, isEmpty);
      expect(rig.phase, OrbPhase.listening);
      expect(rig.state.closing, isFalse);
      expect(rig.state.willClose, isFalse);
    });

    test('an answer is said once and has no Undo', () async {
      rig.player.startWith([
        trackModel(1, title: 'Munbe Vaa', artist: 'Rahman'),
      ]);
      rig.backend.resolver = (_) => const VoiceResolution(
        action: VoiceAction.whatIsPlaying,
        confident: true,
        confidence: 100,
      );
      await rig.open();
      rig.input.say("what's playing");
      await rig.settle();

      expect(rig.client.spoken, ['Paused on Munbe Vaa by Rahman.']);
      expect(rig.phase, OrbPhase.listening);
    });

    test(
      'a tap while the choice is being said stops it before it plays',
      () async {
        rig.client.autoFinish = false;
        rig.backend.resolver = (_) => songResolution();
        await rig.open();
        rig.input.say('play munbe vaa');
        await rig.settle();
        expect(rig.client.speaking, isTrue);

        await rig.voice.onOrbTap();
        await rig.settle();

        expect(rig.player.queue, isEmpty);
        expect(rig.phase, OrbPhase.listening);
      },
    );

    test('what is not a command goes to the assistant', () async {
      rig.backend.script = (_) => _reply('Here is something calm.');
      await rig.open();
      rig.input.say('something to relax to');
      await rig.settle();

      expect(rig.backend.resolved, ['something to relax to']);
      expect(rig.backend.requests.single.message, 'something to relax to');
      expect(rig.client.spoken, ['Here is something calm.']);
    });
  });

  group('a slow assistant', () {
    test('is told to the person, out loud', () async {
      final r = _Rig(
        assistantTimings: const AssistantTimings(
          firstReply: Duration(milliseconds: 40),
        ),
      );
      addTearDown(r.dispose);
      await r.open();
      r.input.say('something to relax to');
      await r.settle(5);

      const message =
          'The assistant is taking too long. Try again, or ask for a song by name.';
      expect(r.client.spoken, [message]);
      expect(r.state.reply, message);
      expect(r.phase, OrbPhase.paused);
      expect(r.state.orb.reason, PauseReason.error);
    });
  });

  group('what the page shows', () {
    test('the steps of the assistant reach the page', () async {
      await rig.open();
      rig.input.say('something calm');
      await rig.settle();
      final call = rig.backend.last;
      call.emit(
        const StatusEvent(
          step: 'tool',
          tool: 'search_library',
          text: 'Searching your library',
        ),
      );
      await rig.settle();
      expect(rig.phase, OrbPhase.thinking);
      expect(rig.state.step, 'Searching your library');
      expect(rig.state.tool, 'search_library');

      await call.say('Here you go.');
      call.emit(const DoneEvent(conversationId: 1, turns: 1));
      await call.finish();
      await rig.settle();
      expect(rig.state.step, 'Searching your library', reason: 'kept to show');
    });

    test('the caption follows the voice, sentence by sentence', () async {
      rig.client.autoFinish = false;
      await rig.open();
      rig.input.say('tell me about jazz');
      await rig.settle();
      final call = rig.backend.last;
      await call.say('Jazz began in New Orleans. ');
      await call.say('It grew from blues. ');
      await rig.settle();
      expect(
        rig.state.reply,
        'Jazz began in New Orleans. It grew from blues. ',
      );
      expect(rig.state.spoken, 'Jazz began in New Orleans.');

      rig.client.finish();
      await rig.settle();
      expect(
        rig.state.spoken,
        'Jazz began in New Orleans. It grew from blues.',
      );
    });

    test('the last turn gives way when the person speaks again', () async {
      rig.backend.script = (_) => _reply('Ok. Playing.');
      await rig.open();
      rig.input.say('hello');
      await rig.settle();
      expect(rig.state.reply, 'Ok. Playing.');
      expect(rig.phase, OrbPhase.listening);

      rig.input.partial('and');
      await rig.settle();
      expect(rig.state.reply, isEmpty);
      expect(rig.state.spoken, isEmpty);
    });

    test('a failed turn keeps its error for the page', () async {
      rig.backend.script = (_) => [
        const ErrorEvent(code: 'model_unavailable', message: 'Nope.'),
      ];
      await rig.open();
      rig.input.say('hi');
      await rig.settle();
      expect(rig.state.failure?.code, 'model_unavailable');
      expect(rig.state.orb.reason, PauseReason.error);
    });

    test('a song the assistant starts is the one up first', () async {
      rig.client.autoFinish = false;
      rig.backend.script = (_) => [
        PlayAction('a1', tracks: [card(1)]),
        const DeltaEvent('Playing it.'),
        const DoneEvent(conversationId: 1, turns: 1),
      ];
      await rig.open();
      rig.input.say('play something');
      await rig.settle();
      expect(rig.state.upFirst?.id, 1);
    });
  });

  group('commands on the phone', () {
    test('pause is said and shown, and the music stays paused after', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.open();
      expect(rig.player.playing, isFalse, reason: 'paused to listen');

      rig.input.say('pause');
      await rig.settle();
      expect(rig.state.reply, 'Paused.');
      expect(rig.client.spoken, ['Paused.']);
      expect(rig.phase, OrbPhase.listening);

      await rig.voice.leave();
      expect(rig.player.playing, isFalse, reason: 'it was asked to stop');
    });

    test('next is said, and the music comes back after', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.open();
      rig.input.say('next');
      await rig.settle();
      expect(rig.state.reply, 'Next song.');
      expect(rig.client.spoken, ['Next song.']);

      await rig.voice.leave();
      expect(rig.player.playing, isTrue);
      expect(rig.player.index, 1);
    });

    test('pause, then next, brings the music back', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.open();
      rig.input.say('pause');
      await rig.settle();
      rig.input.say('skip');
      await rig.settle();

      await rig.voice.leave();
      expect(rig.player.playing, isTrue);
    });
  });
}
