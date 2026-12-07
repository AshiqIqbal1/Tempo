import 'dart:async';

import 'package:fake_async/fake_async.dart';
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

const _testTimings = VoiceTimings(
  confirmWait: Duration(milliseconds: 80),
  // Far longer than a test takes to run, so a listen that is ended by hand
  // right after it began is always one that ended at once.
  quickEnd: Duration(milliseconds: 200),
  retry: Duration(milliseconds: 20),
  retryCap: Duration(milliseconds: 80),
  duckRelease: Duration(milliseconds: 60),
  // No window: a loss of the audio is another app's, as in a test that
  // plays the focus by hand.
  recognizerGrab: Duration.zero,
);

class _Rig {
  _Rig({
    MicStatus mic = MicStatus.granted,
    AssistantSettings? settings,
    AssistantTimings assistantTimings = const AssistantTimings(),
    VoiceTimings timings = _testTimings,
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

/// "Play X next", as the server answers it.
VoiceResolution _nextResolution({int id = 7, String name = 'Munbe Vaa'}) =>
    VoiceResolution(
      action: VoiceAction.playNext,
      confident: true,
      confidence: 100,
      name: name,
      subtitle: 'A. R. Rahman',
      mode: PlayMode.next,
      tracks: [card(id, title: name)],
      total: 1,
    );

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

    test('leaves the music that is playing alone', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.open();
      expect(rig.player.playing, isTrue);
      expect(rig.player.calls, isEmpty);
      expect(rig.phase, OrbPhase.listening);
    });

    test('does not touch the player when nothing was playing', () async {
      await rig.open();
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
      'what is said is sent as a voice message and the reply is shown',
      () async {
        rig.backend.script = (_) => _reply('Sure. Playing some rock.');
        await rig.open();
        rig.input.say('play some rock');
        await rig.settle();

        expect(rig.backend.requests.single.message, 'play some rock');
        expect(rig.backend.requests.single.voice, isTrue);
        expect(rig.state.reply, 'Sure. Playing some rock.');
        expect(rig.phase, OrbPhase.listening, reason: 'the mic reopens');
        expect(rig.input.listens, 2);
      },
    );

    test(
      'a sentence said while a turn winds down is sent once it ends',
      () async {
        rig.backend.script = (_) => _reply('Sure. Playing some rock.');
        await rig.open();
        rig.backend.resolveGate = Completer<void>();
        final chat = rig.container.read(chatControllerProvider.notifier);
        final first = chat.send('play munbe vaa');
        await rig.settle();
        expect(rig.container.read(chatControllerProvider).busy, isTrue);

        rig.input.say('play some rock');
        await rig.settle();
        rig.backend.resolveGate!.complete();
        await first;
        await rig.settle();

        expect(rig.backend.resolved, ['play munbe vaa', 'play some rock']);
        expect(rig.backend.requests.last.message, 'play some rock');
        expect(rig.backend.requests.last.voice, isTrue);
      },
    );

    test(
      'a song the interrupted turn starts is not said as the next one\'s',
      () async {
        rig.backend.script = (_) => _reply('Sure. Playing some rock.');
        rig.backend.resolver = (text) => text == 'play munbe vaa'
            ? VoiceResolution(
                action: VoiceAction.playSong,
                confident: true,
                confidence: 100,
                name: 'Munbe Vaa',
                tracks: [card(7, title: 'Munbe Vaa')],
                total: 1,
              )
            : null;
        await rig.open();
        rig.backend.resolveGate = Completer<void>();
        final chat = rig.container.read(chatControllerProvider.notifier);
        final first = chat.send('play munbe vaa');
        await rig.settle();

        rig.input.say('play some rock');
        await rig.settle();
        rig.backend.resolveGate!.complete();
        await first;
        await rig.settle();

        expect(rig.player.snapshot().current?.id, 7);
        expect(rig.backend.requests.last.message, 'play some rock');
        expect(rig.state.upFirst, isNull);
        expect(rig.client.spoken, isNot(contains('Playing Munbe Vaa')));
      },
    );

    test('goes through thinking and speaking on the way', () async {
      final seen = <OrbPhase>[];
      rig.container.listen(voiceControllerProvider, (prev, next) {
        if (seen.isEmpty || seen.last != next.orb.phase) {
          seen.add(next.orb.phase);
        }
      });
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.say('play munbe vaa');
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

    test('a reply is saved in the chat as text', () async {
      rig.backend.script = (_) => _reply('Hello.');
      await rig.open();
      rig.input.say('hi there');
      await rig.settle();
      final messages = rig.container.read(chatControllerProvider).messages;
      expect(messages.map((m) => m.text), ['hi there', 'Hello.']);
      expect(messages.first.voice, isTrue);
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

  // A pause in the middle of a request must not end it: the recognizer is told
  // how long a quiet to allow, and a whole command is not held back for it.
  group('a pause in the middle of a request', () {
    test('the command listen allows a quiet of 1.5 to 2 seconds', () async {
      await rig.open();

      expect(
        rig.input.pauseTolerance,
        greaterThanOrEqualTo(const Duration(milliseconds: 1500)),
      );
      expect(
        rig.input.pauseTolerance,
        lessThanOrEqualTo(const Duration(seconds: 2)),
      );
    });

    test('pause, next, previous and shuffle are acted on at once, the rest '
        'wait for the quiet', () async {
      await rig.open();
      final now = rig.input.actNow!;

      for (final quick in ['next', 'Pause.', 'skip', 'previous', 'shuffle']) {
        expect(now(quick), isTrue, reason: quick);
      }
      for (final more in ['play', 'play moon river', 'next to me', 'call']) {
        expect(now(more), isFalse, reason: more);
      }
    });

    test('the answer to a question listens as before', () async {
      rig.backend.script = (_) => _reply('Ok.');
      await rig.open();
      rig.input.say('play jazz or maybe', confidence: 0.3);
      await rig.settle();

      expect(rig.state.orb.reason, PauseReason.confirm);
      expect(rig.input.pauseTolerance, Duration.zero);
      expect(rig.input.actNow, isNull);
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

    test('no answer drops the question and listens again', () async {
      await rig.open();
      rig.input.say('mumble', confidence: 0.2);
      await rig.settle();
      expect(rig.state.pending, 'mumble');

      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(rig.state.pending, isNull);
      expect(rig.phase, OrbPhase.listening, reason: 'never left waiting');
      expect(rig.input.listening, isTrue);
      expect(rig.backend.requests, isEmpty);
    });

    test('empty words are not sent', () async {
      await rig.open();
      rig.input.say('   ');
      await rig.settle();
      expect(rig.backend.requests, isEmpty);
    });
  });

  group('always listening', () {
    test('stays listening through ten minutes of silence', () {
      fakeAsync((async) {
        final r = _Rig();
        unawaited(r.voice.start());
        async.flushMicrotasks();
        expect(r.phase, OrbPhase.listening);

        async.elapse(const Duration(minutes: 10));

        expect(r.phase, OrbPhase.listening);
        expect(r.input.listening, isTrue);
        expect(r.input.cancels, 0, reason: 'the microphone is never closed');
        r.dispose();
      });
    });

    test('keeps asking the recognizer again as its listens run out', () {
      fakeAsync((async) {
        final r = _Rig();
        unawaited(r.voice.start());
        async.flushMicrotasks();

        // A phone's recognizer gives up after a few seconds of silence.
        for (var i = 0; i < 100; i++) {
          async.elapse(const Duration(seconds: 6));
          r.input.heardNothing();
          async.flushMicrotasks();
        }

        expect(r.phase, OrbPhase.listening);
        expect(r.input.listens, greaterThan(90));
        r.dispose();
      });
    });

    test('reacts to the first words after a long silence', () async {
      rig.backend.script = (_) => _reply('Ok.');
      await rig.open();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(rig.phase, OrbPhase.listening);

      rig.input.say('play some rock');
      await rig.settle();
      expect(rig.backend.requests.single.message, 'play some rock');
    });

    test('a recognizer that keeps failing is asked again slower each time, '
        'and the orb never pauses', () {
      fakeAsync((async) {
        final r = _Rig();
        unawaited(r.voice.start());
        async.flushMicrotasks();

        // retry 20 ms, doubling, up to 80 ms.
        for (final wait in [20, 40, 80, 80]) {
          final before = r.input.listens;
          r.input.fail();
          async.flushMicrotasks();
          async.elapse(Duration(milliseconds: wait - 1));
          expect(r.input.listens, before, reason: 'not before $wait ms');
          async.elapse(const Duration(milliseconds: 2));
          expect(r.input.listens, before + 1, reason: 'after $wait ms');
          expect(r.phase, OrbPhase.listening);
        }
        r.dispose();
      });
    });

    test(
      'a listen that ran a while before it ended is asked again at once',
      () {
        fakeAsync((async) {
          final r = _Rig(
            timings: const VoiceTimings(
              // Any listen counts as a real one after this long, in real time.
              quickEnd: Duration.zero,
              retry: Duration(seconds: 5),
              recognizerGrab: Duration.zero,
            ),
          );
          unawaited(r.voice.start());
          async.flushMicrotasks();
          final before = r.input.listens;

          r.input.heardNothing();
          async.flushMicrotasks();

          expect(r.input.listens, before + 1, reason: 'no wait');
          expect(r.phase, OrbPhase.listening);
          r.dispose();
        });
      },
    );

    test('words heard after a failed listen reset the waiting', () {
      fakeAsync((async) {
        final r = _Rig();
        r.backend.script = (_) => _reply('Ok.');
        unawaited(r.voice.start());
        async.flushMicrotasks();

        for (var i = 0; i < 4; i++) {
          r.input.fail();
          async.flushMicrotasks();
          async.elapse(const Duration(milliseconds: 100));
        }
        r.input.say('hello');
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 10));
        final before = r.input.listens;

        r.input.fail();
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 21));

        expect(r.input.listens, before + 1, reason: 'back to the short wait');
        r.dispose();
      });
    });

    test('a tap on the listening orb that has heard nothing asks the '
        'recognizer again', () async {
      // The way out of a listen that went deaf: the orb says listening and
      // nothing is.
      await rig.open();
      final listens = rig.input.listens;
      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.phase, OrbPhase.listening);
      expect(rig.input.listens, listens + 1);
      expect(rig.input.listening, isTrue);
    });

    test('a tap while words are being heard changes nothing', () async {
      await rig.open();
      rig.input.partial('play munbe');
      await rig.settle();
      final listens = rig.input.listens;
      final cancels = rig.input.cancels;
      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.phase, OrbPhase.listening);
      expect(rig.input.listens, listens);
      expect(rig.input.cancels, cancels);
      expect(rig.state.heard, 'play munbe');
    });
  });

  group('talking over the voice', () {
    test(
      'a tap while it speaks stops the speech and listens, the song plays on',
      () async {
        rig.client.autoFinish = false;
        rig.backend.resolver = (_) => songResolution();
        await rig.open();
        rig.input.say('play munbe vaa');
        await rig.settle();
        expect(rig.phase, OrbPhase.speaking);
        expect(rig.client.spoken, ['Playing Munbe Vaa']);

        await rig.voice.onOrbTap();
        await rig.settle();

        expect(rig.client.stops, 1);
        expect(rig.phase, OrbPhase.listening);
        expect(rig.input.listening, isTrue);
        expect(rig.player.queue.map((t) => t.id), [7]);
        expect(rig.player.playing, isTrue);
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

    test('what the cancelled reply would have said never shows', () async {
      await rig.open();
      rig.input.say('go');
      await rig.settle();
      final call = rig.backend.last;
      await rig.voice.onOrbTap();
      await rig.settle();
      call.emit(const DeltaEvent('Late words. '));
      await rig.settle();
      expect(rig.client.spoken, isEmpty);
      expect(rig.state.reply, isEmpty);
    });

    test('the microphone is shut while the line is said, then opens', () async {
      rig.client.autoFinish = false;
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.say('play munbe vaa');
      await rig.settle();
      expect(rig.client.speaking, isTrue);
      expect(
        rig.input.listening,
        isFalse,
        reason: 'it would hear its own voice',
      );

      rig.client.finish();
      await rig.settle();
      expect(rig.input.listening, isTrue);
      expect(rig.phase, OrbPhase.listening);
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
      'keeps playing while voice mode is open and after it is left',
      () async {
        rig.player.startWith([trackModel(1), trackModel(2)]);
        await rig.open();
        await rig.settle(2);
        await rig.voice.leave();

        expect(rig.player.playing, isTrue);
        expect(
          rig.player.calls,
          isEmpty,
          reason: 'voice mode never pauses it or starts it again',
        );
      },
    );

    test('music that was paused before stays paused', () async {
      rig.player.startWith([trackModel(1)], isPlaying: false);
      await rig.open();
      await rig.voice.leave();
      expect(rig.player.playing, isFalse);
      expect(rig.player.calls, isEmpty);
    });

    test('music started by the assistant keeps voice mode open', () async {
      rig.backend.script = (_) => _reply(
        'Playing rock.',
        before: [
          PlayAction('a1', tracks: [card(7)]),
        ],
      );
      await rig.open();
      rig.input.say('play some rock');
      await rig.settle(5);
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(rig.player.queue.map((t) => t.id), [7]);
      expect(rig.player.playing, isTrue);
      expect(rig.phase, OrbPhase.listening);
      expect(rig.input.listening, isTrue, reason: 'still listening');
    });

    test('a song the assistant starts is said as Playing and its title, '
        'not the words of the reply', () async {
      rig.backend.script = (_) => _reply(
        'Sure, here is some rock for you.',
        before: [
          PlayAction('a1', tracks: [card(7, title: 'Rock It')]),
        ],
      );
      await rig.open();
      rig.input.say('play some rock');
      await rig.settle(5);

      expect(rig.client.spoken, ['Playing Rock It']);
      expect(rig.state.upFirst?.id, 7);
      expect(
        rig.state.reply,
        'Sure, here is some rock for you.',
        reason: 'what the assistant wrote stays on the screen',
      );
    });

    test('an assistant answer that starts no song is not said', () async {
      rig.backend.script = (_) => _reply('Here is something calm.');
      await rig.open();
      rig.input.say('something to relax to');
      await rig.settle();

      expect(rig.client.spoken, isEmpty);
      expect(rig.state.reply, 'Here is something calm.');
    });

    test('is not touched on leaving after the assistant started it', () async {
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
      expect(rig.player.calls.length, calls, reason: 'no resume over it');
      expect(rig.player.playing, isTrue);
    });
  });

  // The phone's speech engine asks for the audio focus itself when it speaks
  // a line, as the recognizer does when it listens. That is this app, not
  // another one, and the person must be able to talk once the line is said.
  group('when the voice takes the audio itself', () {
    _Rig voiced() {
      final r = _Rig(
        timings: const VoiceTimings(
          recognizerGrab: Duration(milliseconds: 150),
          focusReturn: Duration(milliseconds: 150),
          quickEnd: Duration(milliseconds: 200),
          retry: Duration(milliseconds: 20),
          retryCap: Duration(milliseconds: 80),
        ),
      );
      addTearDown(r.dispose);
      r.client.focusAudio = r.audio;
      r.client.autoFinish = false;
      r.backend.resolver = (_) => songResolution();
      return r;
    }

    test('the line that starts a song is said and the orb listens after '
        'it', () async {
      final r = voiced();
      await r.open();
      // Past the moment in which a loss is put down to the recognizer.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      r.input.say('play munbe vaa');
      await r.settle(2);
      expect(r.client.speaking, isTrue);
      expect(r.phase, OrbPhase.speaking, reason: 'not paused by its own voice');

      r.client.finish();
      await r.settle(2);
      expect(r.phase, OrbPhase.listening);
      expect(r.input.listening, isTrue, reason: 'talk again at once');
    });

    test('a call that takes the audio while the line is said still '
        'pauses', () async {
      final r = voiced();
      await r.open();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      r.input.say('play munbe vaa');
      await r.settle(2);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(r.client.speaking, isTrue);

      r.audio.takeAudio();
      await r.settle(2);
      expect(r.phase, OrbPhase.paused);
      expect(r.state.orb.reason, PauseReason.audioTaken);
    });
  });

  group('when the audio is taken', () {
    test('the line that is said stops and the mic stays shut', () async {
      rig.client.autoFinish = false;
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.say('play munbe vaa');
      await rig.settle();
      expect(rig.client.speaking, isTrue);
      rig.audio.takeAudio();
      await rig.settle();

      expect(rig.client.stops, 1);
      expect(rig.phase, OrbPhase.paused);
      expect(rig.state.orb.reason, PauseReason.audioTaken);
      final listens = rig.input.listens;
      await rig.settle(5);
      expect(rig.input.listens, listens, reason: 'never reopens by itself');
    });

    test('the request is cancelled', () async {
      await rig.open();
      rig.input.say('hi');
      await rig.settle();
      final call = rig.backend.last;
      rig.audio.takeAudio();
      await rig.settle();

      expect(call.canceled, isTrue);
      expect(rig.phase, OrbPhase.paused);
      expect(rig.state.orb.reason, PauseReason.audioTaken);
    });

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
          recognizerGrab: Duration(milliseconds: 150),
          focusReturn: Duration(milliseconds: 150),
          quickEnd: Duration(milliseconds: 200),
          retry: Duration(milliseconds: 20),
          retryCap: Duration(milliseconds: 80),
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
        r.backend.resolver = (_) => songResolution();
        await r.open();
        r.input.say('play munbe vaa');
        await r.settle(2);

        expect(r.client.spoken, ['Playing Munbe Vaa']);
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

    test('a slow assistant is shown to the person, not said', () async {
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
      expect(r.client.spoken, isEmpty);
      expect(r.state.reply, message);
      expect(r.phase, OrbPhase.paused);
      expect(r.state.orb.reason, PauseReason.error);
    });
  });

  group('leaving', () {
    test(
      'stops everything: speech, request, recognizer and audio session',
      () async {
        rig.client.autoFinish = false;
        rig.backend.resolver = (_) => songResolution();
        await rig.open();
        rig.input.say('play munbe vaa');
        await rig.settle();
        expect(rig.client.speaking, isTrue);
        await rig.voice.leave();
        expect(rig.client.stops, 1);
        expect(rig.input.cancels, greaterThan(0));
        expect(rig.audio.ends, 1);
      },
    );

    test('cancels a request that is still running', () async {
      await rig.open();
      rig.input.say('hi');
      await rig.settle();
      final call = rig.backend.last;
      await rig.voice.leave();
      expect(call.canceled, isTrue);
    });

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

    test('the microphone is closed, and no listen starts again', () async {
      await rig.open();
      expect(rig.input.listening, isTrue);
      await rig.voice.leave();
      expect(rig.input.listening, isFalse);
      rig.input.heardNothing();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(rig.input.listening, isFalse, reason: 'no restart after leaving');
    });

    test('disposing the controller closes the microphone', () async {
      await rig.open();
      rig.sub.close();
      rig.container.invalidate(voiceControllerProvider);
      await rig.settle();
      expect(rig.input.listening, isFalse);
      expect(rig.audio.ends, 1);
    });
  });

  group('a command the server reads', () {
    test('says Playing and the title, with no artist', () async {
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.say('play munbe vaa');
      await rig.settle();

      expect(rig.backend.requests, isEmpty, reason: 'no assistant');
      expect(rig.client.spoken, ['Playing Munbe Vaa']);
      expect(rig.state.reply, 'Playing Munbe Vaa');
      expect(rig.backend.resolved, ['play munbe vaa']);
      expect(rig.player.queue.map((t) => t.id), [7]);
      expect(rig.player.playing, isTrue);
    });

    test('the chat keeps the full line with the artist', () async {
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.say('play munbe vaa');
      await rig.settle();

      final texts = rig.container
          .read(chatControllerProvider)
          .messages
          .map((m) => m.text);
      expect(texts, contains('Playing Munbe Vaa by A. R. Rahman.'));
    });

    test('a guess is said the same way', () async {
      rig.backend.resolver = (_) =>
          songResolution(confident: false, confidence: 72);
      await rig.open();
      rig.input.say('play moonbay vaa');
      await rig.settle();

      expect(rig.client.spoken, ['Playing Munbe Vaa']);
      expect(rig.player.queue.map((t) => t.id), [7]);
    });

    test('shuffling is said as Playing as well', () async {
      rig.backend.resolver = (_) => const VoiceResolution(
        action: VoiceAction.playPlaylist,
        confident: true,
        confidence: 100,
        name: 'Chill Vibes',
        shuffle: true,
        tracks: [
          AssistantCard(
            id: 3,
            title: 'Slow Dive',
            artist: 'Ana',
            album: 'Calm',
            seconds: 200,
          ),
        ],
        total: 1,
      );
      await rig.open();
      rig.input.say('shuffle my chill vibes playlist');
      await rig.settle();

      expect(rig.client.spoken, ['Playing Slow Dive']);
    });

    test('an album is said as the song that starts', () async {
      rig.backend.resolver = (_) => VoiceResolution(
        action: VoiceAction.playAlbum,
        confident: true,
        confidence: 100,
        name: 'Abbey Road',
        subtitle: 'The Beatles',
        tracks: [
          card(1, title: 'Come Together'),
          card(2, title: 'Something'),
        ],
        total: 2,
      );
      await rig.open();
      rig.input.say('play the album abbey road');
      await rig.settle();

      expect(rig.client.spoken, ['Playing Come Together']);
    });

    test('with spoken replies off it is shown and not said', () async {
      final r = _Rig(settings: const AssistantSettings(spokenReplies: false));
      addTearDown(r.dispose);
      r.backend.resolver = (_) => songResolution();
      await r.open();
      r.input.say('play munbe vaa');
      await r.settle();

      expect(r.client.spoken, isEmpty);
      expect(r.state.reply, 'Playing Munbe Vaa');
      expect(r.player.queue.map((t) => t.id), [7]);
    });

    test(
      'voice mode stays open and listening, and Undo is in the chat',
      () async {
        rig.backend.resolver = (_) => songResolution();
        await rig.open();
        rig.input.say('play munbe vaa');
        await rig.settle();
        await Future<void>.delayed(const Duration(milliseconds: 250));

        expect(rig.state.upFirst?.id, 7);
        expect(rig.phase, OrbPhase.listening);
        expect(rig.input.listening, isTrue);
        expect(
          rig.container.read(chatControllerProvider).undoableId,
          'voice-1',
          reason: 'the chat has the Undo',
        );
      },
    );

    test('a command that does not start music is shown, not said', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.backend.resolver = (_) => const VoiceResolution(
        action: VoiceAction.clearQueue,
        confident: true,
        confidence: 100,
      );
      await rig.open();
      rig.input.say('clear the queue');
      await rig.settle();

      expect(rig.client.spoken, isEmpty);
      expect(rig.state.reply, 'Cleared the queue.');
      expect(rig.player.queue, isEmpty);
      expect(rig.phase, OrbPhase.listening);
    });

    test('an answer is shown, not said', () async {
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

      expect(rig.client.spoken, isEmpty);
      expect(rig.state.reply, 'This is Munbe Vaa by Rahman.');
      expect(rig.phase, OrbPhase.listening);
    });

    test('a spoken sentence is asked about as said in voice mode', () async {
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.say('hey mister minor');
      await rig.settle();

      expect(rig.backend.resolved, ['hey mister minor']);
      expect(rig.backend.resolvedVoice, [true]);
      expect(rig.client.spoken, ['Playing Munbe Vaa']);
    });

    test('what is not a command goes to the assistant', () async {
      rig.backend.script = (_) => _reply('Here is something calm.');
      await rig.open();
      rig.input.say('something to relax to');
      await rig.settle();

      expect(rig.backend.resolved, ['something to relax to']);
      expect(rig.backend.requests.single.message, 'something to relax to');
    });
  });

  group('talking to it like a person', () {
    test('says a song and it plays, with nothing else to do', () async {
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.say('play munbe vaa');
      await rig.settle();

      expect(rig.player.queue.map((t) => t.id), [7]);
      expect(rig.player.playing, isTrue);
      expect(rig.phase, OrbPhase.listening);
    });

    test('another song said while one plays switches to it at once', () async {
      rig.player.startWith([trackModel(1, title: 'Old Song'), trackModel(2)]);
      rig.backend.resolver = (_) => songResolution(id: 9, name: 'New Song');
      await rig.open();
      rig.input.say('play new song');
      await rig.settle();

      expect(rig.player.queue.map((t) => t.id), [9]);
      expect(rig.player.index, 0);
      expect(rig.player.playing, isTrue);
      expect(rig.player.calls, contains('playNow'));
      expect(
        rig.player.calls,
        isNot(contains('pause')),
        reason: 'no stop in between',
      );
      expect(rig.client.spoken, ['Playing New Song']);
      expect(rig.phase, OrbPhase.listening);
      expect(rig.input.listening, isTrue);
    });

    test('the switch does not wait for the voice to finish', () async {
      rig.client.autoFinish = false;
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.backend.resolver = (_) => songResolution(id: 9, name: 'New Song');
      await rig.open();
      rig.input.say('play new song');
      await rig.settle();

      expect(rig.client.speaking, isTrue, reason: 'still being said');
      expect(rig.player.queue.map((t) => t.id), [9]);
      expect(rig.player.playing, isTrue);
    });

    test('three songs one after another each take over', () async {
      var n = 0;
      rig.backend.resolver = (_) {
        n++;
        return songResolution(id: 10 + n, name: 'Song $n');
      };
      await rig.open();
      for (var i = 1; i <= 3; i++) {
        rig.input.say('play song $i');
        await rig.settle();
        expect(rig.player.queue.map((t) => t.id), [10 + i]);
        expect(rig.phase, OrbPhase.listening);
      }
      expect(rig.client.spoken, [
        'Playing Song 1',
        'Playing Song 2',
        'Playing Song 3',
      ]);
    });

    test('play it next queues it behind the song that plays', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.backend.resolver = (_) => _nextResolution();
      await rig.open();
      rig.input.say('play munbe vaa next');
      await rig.settle();

      expect(rig.player.queue.map((t) => t.id), [1, 7, 2]);
      expect(rig.player.index, 0, reason: 'the song that plays is not cut');
      expect(rig.player.playing, isTrue);
      expect(rig.player.calls, contains('playNext'));
      expect(rig.player.calls, isNot(contains('playNow')));
      expect(rig.phase, OrbPhase.listening);
      expect(rig.input.listening, isTrue);
    });

    test('play it next says nothing, and shows what it did', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.backend.resolver = (_) => _nextResolution();
      await rig.open();
      rig.input.say('play munbe vaa next');
      await rig.settle();

      expect(rig.client.spoken, isEmpty);
      expect(rig.state.reply, contains('plays next'));
    });

    test('play it next with nothing queued starts it', () async {
      rig.backend.resolver = (_) => _nextResolution();
      await rig.open();
      rig.input.say('play munbe vaa next');
      await rig.settle();

      expect(rig.player.queue.map((t) => t.id), [7]);
      expect(rig.player.playing, isTrue);
      expect(rig.client.spoken, ['Playing Munbe Vaa']);
    });

    test('adding to the queue says nothing and keeps listening', () async {
      rig.player.startWith([trackModel(1)]);
      rig.backend.resolver = (_) => VoiceResolution(
        action: VoiceAction.addToQueue,
        confident: true,
        confidence: 100,
        name: 'Munbe Vaa',
        mode: PlayMode.append,
        tracks: [card(7, title: 'Munbe Vaa')],
        total: 1,
      );
      await rig.open();
      rig.input.say('add munbe vaa to the queue');
      await rig.settle();

      expect(rig.player.queue.map((t) => t.id), [1, 7]);
      expect(rig.client.spoken, isEmpty);
      expect(rig.input.listening, isTrue);
    });

    test('pause is shown, not said, and the music stays paused', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.open();
      expect(rig.player.playing, isTrue);

      rig.input.say('pause');
      await rig.settle();
      expect(rig.state.reply, 'Paused.');
      expect(rig.client.spoken, isEmpty);
      expect(rig.phase, OrbPhase.listening);

      await rig.voice.leave();
      expect(rig.player.playing, isFalse, reason: 'it was asked to stop');
    });

    test('next is shown, not said, and the music keeps playing', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.open();
      rig.input.say('next');
      await rig.settle();
      expect(rig.state.reply, 'Next song.');
      expect(rig.client.spoken, isEmpty);

      await rig.voice.leave();
      expect(rig.player.playing, isTrue);
      expect(rig.player.index, 1);
    });

    test('pause, then play a song, then it plays', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.say('pause');
      await rig.settle();
      expect(rig.player.playing, isFalse);

      rig.input.say('play munbe vaa');
      await rig.settle();
      expect(rig.player.playing, isTrue);
      expect(rig.player.queue.map((t) => t.id), [7]);
      expect(rig.client.spoken, ['Playing Munbe Vaa']);
    });
  });

  group('the music is lowered while the owner speaks', () {
    test('as soon as words are heard', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.open();
      expect(rig.player.volume, 1);

      rig.input.partial('play');
      await rig.settle();

      expect(rig.player.volume, closeTo(0.25, 1e-9));
      expect(rig.player.playing, isTrue, reason: 'lowered, not stopped');
    });

    test('once for a whole run of words', () async {
      rig.player.startWith([trackModel(1)]);
      await rig.open();
      for (final words in ['play', 'play munbe', 'play munbe vaa']) {
        rig.input.partial(words);
        await rig.settle();
      }
      expect(rig.player.volumes, [closeTo(0.25, 1e-9)]);
    });

    test('and back to what it was before the command runs', () async {
      rig.player.startWith([trackModel(1)]);
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.partial('play munbe');
      await rig.settle();
      rig.input.say('play munbe vaa');
      await rig.settle();

      expect(rig.player.volumes.first, closeTo(0.25, 1e-9));
      final raised = rig.player.calls.indexOf('setVolume', 1);
      final started = rig.player.calls.indexOf('playNow');
      expect(raised, isNonNegative, reason: 'raised again');
      expect(raised, lessThan(started), reason: 'before the song changes');
      expect(rig.player.volume, 1);
    });

    test(
      'a volume command works on the real volume, not the lowered one',
      () async {
        rig.player.startWith([trackModel(1)]);
        rig.player.volume = 0.8;
        rig.backend.script = (_) => [
          const ControlAction('c1', ControlKind.volumeUp),
          const DeltaEvent('Louder.'),
          const DoneEvent(conversationId: 1, turns: 1),
        ];
        await rig.open();
        rig.input.partial('turn it');
        await rig.settle();
        expect(rig.player.volume, closeTo(0.2, 1e-9));
        rig.input.say('turn it up');
        await rig.settle();

        expect(rig.player.volume, closeTo(0.9, 1e-9));
      },
    );

    test('and back when no sentence follows the words', () async {
      rig.player.startWith([trackModel(1)]);
      await rig.open();
      rig.input.partial('play');
      await rig.settle();
      expect(rig.player.volume, closeTo(0.25, 1e-9));

      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(rig.player.volume, 1);
    });

    test('and back when the listen ends with nothing', () async {
      rig.player.startWith([trackModel(1)]);
      await rig.open();
      rig.input.partial('la la');
      await rig.settle();
      rig.input.heardNothing();
      await rig.settle();
      expect(rig.player.volume, 1);
    });

    test('words keep it lowered until they stop', () async {
      rig.player.startWith([trackModel(1)]);
      await rig.open();
      for (var i = 0; i < 4; i++) {
        rig.input.partial('play ${'x ' * i}');
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(rig.player.volume, closeTo(0.25, 1e-9));
      }
    });

    test('a volume the owner set meanwhile is not overwritten', () async {
      rig.player.startWith([trackModel(1)]);
      await rig.open();
      rig.input.partial('volume');
      await rig.settle();
      rig.player.volume = 0.6;

      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(rig.player.volume, 0.6);
    });

    test('music that is not playing is not touched', () async {
      rig.player.startWith([trackModel(1)], isPlaying: false);
      await rig.open();
      rig.input.partial('play');
      await rig.settle();
      expect(rig.player.volumes, isEmpty);
    });

    test('nothing playing, nothing to lower', () async {
      await rig.open();
      rig.input.partial('play');
      await rig.settle();
      expect(rig.player.volumes, isEmpty);
    });

    test('the voice that says Playing is heard over lowered music', () async {
      rig.client.autoFinish = false;
      rig.player.startWith([trackModel(1)]);
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.say('play munbe vaa');
      await rig.settle();

      expect(rig.client.speaking, isTrue);
      expect(rig.player.volume, closeTo(0.25, 1e-9));

      rig.client.finish();
      await rig.settle();
      expect(rig.player.volume, 1, reason: 'back once it has been said');
    });

    test('leaving while it is lowered brings the volume back', () async {
      rig.player.startWith([trackModel(1)]);
      await rig.open();
      rig.input.partial('play');
      await rig.settle();
      expect(rig.player.volume, closeTo(0.25, 1e-9));

      await rig.voice.leave();
      expect(rig.player.volume, 1);
    });

    test('a tap that stops the voice brings the volume back', () async {
      rig.client.autoFinish = false;
      rig.player.startWith([trackModel(1)]);
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.say('play munbe vaa');
      await rig.settle();
      expect(rig.player.volume, closeTo(0.25, 1e-9));

      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.player.volume, 1);
    });

    test('another app taking the audio brings the volume back', () async {
      rig.player.startWith([trackModel(1)]);
      await rig.open();
      rig.input.partial('play');
      await rig.settle();
      rig.audio.takeAudioForGood();
      await rig.settle();
      expect(rig.player.volume, 1);
    });

    test('an unsure sentence does not leave the music lowered', () async {
      rig.player.startWith([trackModel(1)]);
      await rig.open();
      rig.input.partial('mumble');
      await rig.settle();
      rig.input.say('mumble', confidence: 0.2);
      await rig.settle();
      expect(rig.player.volume, 1);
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

    test('the caption is the line that is said', () async {
      rig.client.autoFinish = false;
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      rig.input.say('play munbe vaa');
      await rig.settle();
      expect(rig.state.reply, 'Playing Munbe Vaa');
      expect(rig.state.spoken, 'Playing Munbe Vaa');
    });

    test('the assistant words are the caption as they arrive', () async {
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
      expect(rig.client.spoken, isEmpty);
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

  group('asking which song', () {
    test(
      'a close call is asked aloud and the orb listens for the answer',
      () async {
        rig.backend.resolver = (_) => chooseResolution();
        await rig.open();
        rig.input.say('play netru');
        await rig.settle();

        expect(rig.client.spoken, [
          'Did you mean Netru Aval Irundhaal or Netru Illatha Maatram?',
        ]);
        expect(
          rig.state.reply,
          'Did you mean Netru Aval Irundhaal or Netru Illatha Maatram?',
        );
        expect(rig.player.queue, isEmpty);
        expect(rig.phase, OrbPhase.listening);
        expect(rig.input.listening, isTrue);
        expect(rig.backend.requests, isEmpty);
      },
    );

    test('with spoken replies off it is shown and not said', () async {
      final r = _Rig(settings: const AssistantSettings(spokenReplies: false));
      addTearDown(r.dispose);
      r.backend.resolver = (_) => chooseResolution();
      await r.open();
      r.input.say('play netru');
      await r.settle();

      expect(r.client.spoken, isEmpty);
      expect(r.state.reply, startsWith('Did you mean'));
      expect(r.phase, OrbPhase.listening);
    });

    test('the second one, said aloud, plays that song', () async {
      rig.backend.resolver = (_) => chooseResolution();
      await rig.open();
      rig.input.say('play netru');
      await rig.settle();
      rig.input.say('the second one');
      await rig.settle();

      expect(rig.player.queue.map((t) => t.id), [8]);
      expect(rig.player.playing, isTrue);
      expect(rig.backend.resolved, [
        'play netru',
      ], reason: 'the answer is read on the phone');
      expect(rig.client.spoken.last, 'Playing Netru Illatha Maatram');
      expect(rig.phase, OrbPhase.listening);
    });

    test(
      'an answer the recognizer is unsure of is still taken as the answer',
      () async {
        rig.backend.resolver = (_) => chooseResolution();
        await rig.open();
        rig.input.say('play netru');
        await rig.settle();
        rig.input.say('first', confidence: 0.2);
        await rig.settle();

        expect(
          rig.state.pending,
          isNull,
          reason: 'no "Did I hear that right?" for an answer',
        );
        expect(rig.player.queue.map((t) => t.id), [7]);
      },
    );

    test('none of these plays nothing and listens on', () async {
      rig.backend.resolver = (_) => chooseResolution();
      await rig.open();
      rig.input.say('play netru');
      await rig.settle();
      rig.input.say('none of these');
      await rig.settle();

      expect(rig.player.queue, isEmpty);
      expect(rig.state.reply, 'Okay.');
      expect(rig.phase, OrbPhase.listening);
    });
  });
}
