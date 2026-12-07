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
import 'fake_wake.dart';
import 'support.dart';

const _timings = VoiceTimings(
  confirmWait: Duration(milliseconds: 80),
  quickEnd: Duration(milliseconds: 200),
  retry: Duration(milliseconds: 20),
  retryCap: Duration(milliseconds: 80),
  duckRelease: Duration(milliseconds: 60),
  recognizerGrab: Duration.zero,
  wakeCooldown: Duration(milliseconds: 150),
);

const _waiting = OrbState(OrbPhase.paused, reason: PauseReason.waiting);

class _Rig {
  _Rig({MicStatus mic = MicStatus.granted}) : micPort = FakeMic(mic) {
    input.mic = wake.mic;
    client.autoFinish = true;
    final storage = MemoryAssistantStorage();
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
        voiceTimingsProvider.overrideWithValue(_timings),
        wakeWordProvider.overrideWithValue(wake),
        wakeCueProvider.overrideWithValue(cue),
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
  final wake = FakeWakeWord();
  final cue = FakeWakeCue();
  final FakeMic micPort;
  late final ProviderContainer container;

  VoiceController get voice => container.read(voiceControllerProvider.notifier);
  VoiceState get state => container.read(voiceControllerProvider);
  MicLog get mic => wake.mic;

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

  /// The person says "hey Tempo".
  Future<void> sayHeyTempo() async {
    wake.hear();
    await settle();
  }

  void dispose() => container.dispose();
}

List<AssistantEvent> _reply(String text) => [
  DeltaEvent(text),
  const DoneEvent(conversationId: 1, turns: 1),
];

void main() {
  late _Rig rig;
  setUp(() => rig = _Rig());
  tearDown(() => rig.dispose());

  group('waiting for the wake word', () {
    test('voice mode opens waiting, with the detector on and the '
        'recognizer off', () async {
      await rig.open();
      expect(rig.state.orb, _waiting);
      expect(rig.state.opening, isFalse);
      expect(rig.wake.loads, 1);
      expect(rig.wake.armed, isTrue);
      expect(rig.input.listens, 0);
      expect(rig.input.listening, isFalse);
      expect(rig.audio.begins, 1);
    });

    test('music that is playing is left alone while it waits', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.open();
      expect(rig.player.playing, isTrue);
      expect(rig.player.calls, isEmpty);
    });

    test('a phone with no detector listens as it did, hands free', () async {
      rig.wake.supported = false;
      await rig.open();
      expect(rig.state.orb.phase, OrbPhase.listening);
      expect(rig.input.listens, 1);
      expect(rig.wake.loads, 0);
      expect(rig.wake.starts, 0);
      expect(rig.state.wakeFailed, isFalse);
    });
  });

  group('hey Tempo leads to the command flow', () {
    test(
      'it gives the cue and the recognizer listens for the command',
      () async {
        await rig.open();
        await rig.sayHeyTempo();
        expect(rig.cue.plays, 1);
        expect(rig.state.orb.phase, OrbPhase.listening);
        expect(rig.input.listens, 1);
        expect(rig.input.listening, isTrue);
        expect(rig.wake.armed, isFalse);
      },
    );

    test('a song said after it plays through the server resolve, then the '
        'orb waits again', () async {
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.say('play munbe vaa');
      await rig.settle();
      expect(rig.backend.resolved, ['play munbe vaa']);
      expect(rig.backend.resolvedVoice, [true]);
      expect(rig.player.playing, isTrue);
      expect(rig.state.orb, _waiting);
      expect(rig.wake.armed, isTrue);
      expect(rig.input.listening, isFalse);
    });

    test(
      'an exact phone command runs on the phone, with no server call',
      () async {
        rig.player.startWith([trackModel(1), trackModel(2)]);
        await rig.open();
        await rig.sayHeyTempo();
        rig.input.say('pause');
        await rig.settle();
        expect(rig.backend.resolved, isEmpty);
        expect(rig.backend.requests, isEmpty);
        expect(rig.player.playing, isFalse);
        expect(rig.state.orb, _waiting);
      },
    );

    test('anything else goes to the assistant, and the orb waits after the '
        'reply', () async {
      rig.backend.script = (_) => _reply('Here is something mellow.');
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.say('something mellow for the evening');
      await rig.settle();
      expect(
        rig.backend.requests.single.message,
        'something mellow for the evening',
      );
      expect(rig.backend.requests.single.voice, isTrue);
      expect(rig.state.reply, 'Here is something mellow.');
      expect(rig.state.orb, _waiting);
      expect(rig.input.listens, 1, reason: 'one listen for one command');
    });

    test('a wake word heard while the recognizer has the microphone is not '
        'a second command', () async {
      await rig.open();
      await rig.sayHeyTempo();
      rig.wake.hear();
      await rig.settle();
      expect(rig.input.listens, 1);
      expect(rig.cue.plays, 1);
    });

    test('nothing said after it goes back to waiting', () async {
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.heardNothing();
      await rig.settle(5);
      expect(rig.state.orb, _waiting);
      expect(rig.wake.armed, isTrue);
      expect(rig.input.listens, 1);
    });

    test('a sentence the recognizer is unsure of is checked by voice, then '
        'the orb waits', () async {
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.say('play munbe vaa', confidence: 0.3);
      await rig.settle();
      expect(rig.state.orb.reason, PauseReason.confirm);
      expect(rig.wake.armed, isFalse);
      rig.input.say('yes');
      await rig.settle();
      expect(rig.backend.resolved, ['play munbe vaa']);
      expect(rig.state.orb, _waiting);
      expect(rig.wake.armed, isTrue);
    });

    test('a question nobody answers is dropped and the orb waits', () async {
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.say('play munbe vaa', confidence: 0.3);
      await rig.settle();
      expect(rig.state.orb.reason, PauseReason.confirm);
      await rig.settle(10);
      expect(rig.state.orb, _waiting);
      expect(rig.wake.armed, isTrue);
    });

    test('a recognizer that fails to start is tried once more, then the orb '
        'waits', () async {
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.fail();
      await rig.settle(5);
      expect(rig.input.listens, 2, reason: 'asked again once');
      rig.input.fail();
      await rig.settle(5);
      expect(rig.state.orb, _waiting);
      expect(rig.input.listens, 2);
      expect(rig.wake.armed, isTrue);
    });
  });

  group('the music steps back and comes back', () {
    setUp(() => rig.player.startWith([trackModel(1), trackModel(2)]));

    test('it is lowered at the wake word and restored when the command '
        'is heard', () async {
      await rig.open();
      expect(rig.player.volumes, isEmpty);
      await rig.sayHeyTempo();
      expect(rig.player.volumes, [VoiceController.duckShare]);
      rig.input.say('pause');
      await rig.settle();
      expect(rig.player.volumes, [VoiceController.duckShare, 1.0]);
    });

    test('it is restored when nothing is said', () async {
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.heardNothing();
      await rig.settle(5);
      expect(rig.player.volumes, [VoiceController.duckShare, 1.0]);
      expect(rig.player.volume, 1.0);
    });

    test('it is restored when voice mode is left mid-command', () async {
      await rig.open();
      await rig.sayHeyTempo();
      expect(rig.player.volume, VoiceController.duckShare);
      await rig.voice.leave();
      expect(rig.player.volume, 1.0);
    });

    test('a volume the person set meanwhile is not overwritten', () async {
      await rig.open();
      await rig.sayHeyTempo();
      await rig.player.setVolume(0.6);
      rig.input.heardNothing();
      await rig.settle(5);
      expect(rig.player.volume, 0.6);
    });

    test('with nothing playing the player is never touched', () async {
      final quiet = _Rig();
      addTearDown(quiet.dispose);
      await quiet.open();
      await quiet.sayHeyTempo();
      quiet.input.heardNothing();
      await quiet.settle(5);
      expect(quiet.player.calls, isEmpty);
    });
  });

  group('the microphone changes hands one at a time', () {
    test('the detector lets go before the recognizer listens, and takes it '
        'back after the recognizer is done', () async {
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.say('play munbe vaa');
      await rig.settle();
      expect(rig.mic.events, [
        'wake.start',
        'wake.stop',
        'input.listen',
        'input.end',
        'wake.start',
      ]);
      expect(rig.mic.overlaps, 0);
    });

    test(
      'the recognizer waits for a microphone that is slow to be let go',
      () async {
        await rig.open();
        final gate = rig.wake.stopGate = Completer<void>();
        rig.wake.hear();
        await rig.settle();
        expect(rig.wake.stops, 1);
        expect(rig.input.listens, 0, reason: 'the detector still has it');
        gate.complete();
        await rig.settle();
        expect(rig.input.listens, 1);
        expect(rig.mic.overlaps, 0);
      },
    );

    test('a tap on the orb hands over the same way', () async {
      await rig.open();
      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.mic.events.take(3), [
        'wake.start',
        'wake.stop',
        'input.listen',
      ]);
      expect(rig.mic.overlaps, 0);
    });

    test('never together across a long run of commands', () async {
      await rig.open();
      for (var i = 0; i < 4; i++) {
        await rig.sayHeyTempo();
        rig.input.heardNothing();
        await Future<void>.delayed(const Duration(milliseconds: 170));
        await rig.settle();
      }
      expect(rig.input.listens, 4);
      expect(rig.mic.overlaps, 0);
    });
  });

  group('the detector pauses and resumes', () {
    test('while the assistant speaks', () async {
      rig.client.autoFinish = false;
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.say('play munbe vaa');
      await rig.settle();
      expect(rig.client.speaking, isTrue);
      expect(rig.wake.armed, isFalse);
      expect(rig.mic.overlaps, 0);
      rig.client.finish();
      await rig.settle();
      expect(rig.wake.armed, isTrue);
      expect(rig.state.orb, _waiting);
    });

    test('during a phone call, then after it', () async {
      await rig.open();
      expect(rig.wake.armed, isTrue);
      rig.audio.takeAudio();
      await rig.settle();
      expect(rig.wake.armed, isFalse);
      expect(rig.state.orb.reason, PauseReason.audioTaken);
      rig.audio.giveAudioBack();
      await rig.settle();
      expect(rig.wake.armed, isTrue);
      expect(rig.state.orb, _waiting);
    });

    test('a call that rings after the wake word ends the command and waits '
        'for the call to end', () async {
      await rig.open();
      await rig.sayHeyTempo();
      rig.audio.takeAudio();
      await rig.settle();
      expect(rig.wake.armed, isFalse);
      expect(rig.input.listening, isFalse);
      rig.audio.giveAudioBack();
      await rig.settle();
      expect(rig.state.orb, _waiting);
      expect(rig.wake.armed, isTrue);
    });

    test(
      'another app that keeps the audio leaves it off until a tap',
      () async {
        await rig.open();
        rig.audio.takeAudioForGood();
        await rig.settle();
        expect(rig.wake.armed, isFalse);
        rig.audio.giveAudioBack();
        await rig.settle();
        expect(rig.wake.armed, isFalse, reason: 'lost for good stays lost');
        await rig.voice.onOrbTap();
        await rig.settle();
        expect(rig.input.listening, isTrue);
      },
    );

    test('when voice mode is left', () async {
      await rig.open();
      await rig.voice.leave();
      expect(rig.wake.armed, isFalse);
      expect(rig.wake.disposes, 1);
      expect(rig.audio.ends, 1);
      rig.wake.hear();
      await rig.settle();
      expect(rig.input.listens, 0);
      expect(rig.cue.plays, 0);
    });

    test('when the provider goes away', () async {
      await rig.open();
      rig.container.invalidate(voiceControllerProvider);
      await rig.settle();
      expect(rig.wake.disposes, greaterThanOrEqualTo(1));
    });

    test('leaving while the detector is still starting does not leave the '
        'microphone open', () async {
      final start = rig.voice.start();
      await rig.voice.leave();
      await start;
      await rig.settle();
      expect(rig.wake.armed, isFalse);
    });
  });

  group('the detector fails', () {
    Future<void> expectTapToTalk(_Rig r) async {
      expect(r.state.wakeFailed, isTrue);
      expect(r.state.orb, _waiting);
      expect(r.wake.armed, isFalse);
      expect(r.input.listens, 0);
      await r.voice.onOrbTap();
      await r.settle();
      expect(r.input.listening, isTrue, reason: 'a tap still starts a listen');
      r.backend.script = (_) => _reply('Done.');
      r.input.say('something mellow');
      await r.settle();
      expect(r.backend.requests.single.message, 'something mellow');
      expect(r.state.orb, _waiting);
      expect(r.state.wakeFailed, isTrue);
    }

    test('a model that will not load falls back to tap to talk, and says so '
        'once', () async {
      rig.wake.canLoad = false;
      await rig.open();
      expect(rig.state.wakeNotice, isTrue);
      expect(rig.container.read(wakeNoticeShownProvider), isTrue);
      await expectTapToTalk(rig);
    });

    test('a load that throws is the same, and never crashes', () async {
      rig.wake.loadThrows = true;
      await rig.open();
      await expectTapToTalk(rig);
    });

    test('a microphone that will not start is the same', () async {
      rig.wake.startFails = true;
      await rig.open();
      expect(rig.wake.starts, 1);
      await expectTapToTalk(rig);
    });

    test('a detector that breaks while it waits falls back to tap', () async {
      await rig.open();
      expect(rig.wake.armed, isTrue);
      rig.wake.breakDown();
      await rig.settle();
      expect(rig.state.wakeFailed, isTrue);
      expect(rig.wake.armed, isFalse);
      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.input.listening, isTrue);
    });

    test('the notice is said once, not each time voice mode opens', () async {
      rig.wake.canLoad = false;
      await rig.open();
      expect(rig.state.wakeNotice, isTrue);
      rig.container.invalidate(voiceControllerProvider);
      rig.container.listen(voiceControllerProvider, (_, _) {});
      await rig.open();
      expect(rig.state.wakeFailed, isTrue);
      expect(rig.state.wakeNotice, isFalse);
    });

    test('it is not retried in a loop', () async {
      rig.wake.canLoad = false;
      await rig.open();
      await rig.voice.onOrbTap();
      rig.input.heardNothing();
      await rig.settle(5);
      expect(rig.wake.loads, 1);
      expect(rig.wake.starts, 0);
    });
  });

  group('repeated and false triggers', () {
    test('two hits at once are one wake', () async {
      await rig.open();
      final gate = rig.wake.stopGate = Completer<void>();
      rig.wake.hear();
      rig.wake.hear();
      await rig.settle();
      gate.complete();
      await rig.settle();
      expect(rig.input.listens, 1);
      expect(rig.cue.plays, 1);
    });

    test('a hit right after the orb waits again is ignored', () async {
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.heardNothing();
      await rig.settle();
      expect(rig.wake.armed, isTrue);
      rig.wake.hear();
      await rig.settle();
      expect(rig.input.listens, 1, reason: 'inside the cooldown');
      expect(rig.cue.plays, 1);
    });

    test('after the cooldown the next one counts', () async {
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.heardNothing();
      await rig.settle(5);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await rig.sayHeyTempo();
      expect(rig.input.listens, 2);
      expect(rig.cue.plays, 2);
    });

    test(
      'a false trigger costs one quiet listen, and the music comes back',
      () async {
        rig.player.startWith([trackModel(1), trackModel(2)]);
        await rig.open();
        await rig.sayHeyTempo();
        rig.input.heardNothing();
        await rig.settle(5);
        expect(rig.state.orb, _waiting);
        expect(rig.player.volume, 1.0);
        expect(rig.backend.requests, isEmpty);
        expect(rig.backend.resolved, isEmpty);
      },
    );
  });

  group('the microphone permission', () {
    test('a refused prompt leaves the detector off and the orb on the '
        'microphone message', () async {
      final r = _Rig(mic: MicStatus.denied)..micPort.answer = MicStatus.denied;
      addTearDown(r.dispose);
      await r.open();
      expect(r.state.orb.reason, PauseReason.micOff);
      expect(r.state.canOpenSettings, isTrue);
      expect(r.wake.loads, 0);
      expect(r.wake.starts, 0);
      expect(r.input.listens, 0);
    });

    test('a microphone refused for good is not asked again', () async {
      final r = _Rig(mic: MicStatus.permanentlyDenied);
      addTearDown(r.dispose);
      await r.open();
      expect(r.state.orb.reason, PauseReason.micOff);
      expect(r.wake.starts, 0);
      await r.voice.onOrbTap();
      await r.settle();
      expect(r.wake.starts, 0);
      expect(r.input.listens, 0);
    });

    test('an allowed prompt starts the detector', () async {
      final r = _Rig(mic: MicStatus.denied);
      addTearDown(r.dispose);
      await r.open();
      expect(r.micPort.requests, 1);
      expect(r.state.orb, _waiting);
      expect(r.wake.armed, isTrue);
    });

    test(
      'allowing it in settings afterwards starts the detector on a tap',
      () async {
        final r = _Rig(mic: MicStatus.denied)
          ..micPort.answer = MicStatus.denied;
        addTearDown(r.dispose);
        await r.open();
        expect(r.wake.starts, 0);
        r.micPort.current = MicStatus.granted;
        await r.voice.onOrbTap();
        await r.settle();
        expect(r.state.orb, _waiting);
        expect(r.wake.armed, isTrue);
      },
    );

    test('a phone with no recognizer shows that, and never arms the '
        'detector', () async {
      rig.input.canInitialize = false;
      await rig.open();
      expect(rig.state.noRecognizer, isTrue);
      expect(rig.state.orb.reason, PauseReason.micOff);
      expect(rig.wake.armed, isFalse);
    });
  });

  group('tapping the orb still talks', () {
    test('a tap while it waits starts a listen at once, with no cue', () async {
      await rig.open();
      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.state.orb.phase, OrbPhase.listening);
      expect(rig.input.listening, isTrue);
      expect(rig.wake.armed, isFalse);
      expect(rig.cue.plays, 0);
    });

    test('what is said after a tap is a command, then the orb waits', () async {
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      await rig.voice.onOrbTap();
      await rig.settle();
      rig.input.say('play munbe vaa');
      await rig.settle();
      expect(rig.backend.resolved, ['play munbe vaa']);
      expect(rig.state.orb, _waiting);
      expect(rig.wake.armed, isTrue);
    });

    test('a tap over the assistant still talks over it', () async {
      rig.client.autoFinish = false;
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.say('play munbe vaa');
      await rig.settle();
      expect(rig.state.orb.phase, OrbPhase.speaking);
      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.state.orb.phase, OrbPhase.listening);
      expect(rig.input.listening, isTrue);
      expect(rig.mic.overlaps, 0);
    });

    test('a tap while words are being heard changes nothing', () async {
      await rig.open();
      await rig.sayHeyTempo();
      rig.input.partial('play munbe');
      await rig.settle();
      await rig.voice.onOrbTap();
      await rig.settle();
      expect(rig.input.listens, 1);
      expect(rig.state.orb.phase, OrbPhase.listening);
      expect(rig.state.heard, 'play munbe');
    });

    test(
      'a tap on a listen that has heard nothing asks for it again',
      () async {
        await rig.open();
        await rig.sayHeyTempo();
        await rig.voice.onOrbTap();
        await rig.settle();
        expect(rig.input.listens, 2);
        expect(rig.state.orb.phase, OrbPhase.listening);
        expect(rig.input.listening, isTrue);
        expect(rig.wake.armed, isFalse);
      },
    );
  });
}
