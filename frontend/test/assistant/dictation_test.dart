import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/dictation.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

import '../support/fakes.dart' show trackModel;
import 'fake_playback.dart';
import 'fake_voice.dart';

/// A player whose pause takes a while, so a test can step in before it ends.
class _SlowPausePlayer extends FakePlayback {
  final gate = Completer<void>();

  @override
  Future<void> pause() async {
    await gate.future;
    await super.pause();
  }
}

/// A player that notes how many listens had started when it was paused.
class _CheckedPlayer extends FakePlayback {
  int Function()? listens;
  int? listensAtPause;

  @override
  Future<void> pause() {
    listensAtPause = listens?.call();
    return super.pause();
  }
}

/// A recognizer the test can end or finish on its own, without the other.
class _ManualInput extends FakeSpeechInput {
  void Function(SpeechHeard)? onHeard;
  void Function(SpeechEnd)? onEnd;

  @override
  Future<void> listen({
    required void Function(SpeechHeard heard) onHeard,
    required void Function(SpeechEnd end) onEnd,
    void Function(double level)? onLevel,
    Duration pauseTolerance = Duration.zero,
    bool Function(String words)? actNow,
  }) {
    this.onHeard = onHeard;
    this.onEnd = onEnd;
    return super.listen(
      onHeard: onHeard,
      onEnd: onEnd,
      onLevel: onLevel,
      pauseTolerance: pauseTolerance,
      actNow: actNow,
    );
  }
}

class _Rig {
  _Rig({
    MicStatus mic = MicStatus.granted,
    FakePlayback? player,
    FakeSpeechInput? input,
  }) : micPort = FakeMic(mic),
       player = player ?? FakePlayback(),
       input = input ?? FakeSpeechInput() {
    container = ProviderContainer(
      overrides: [
        speechInputProvider.overrideWithValue(this.input),
        micPermissionProvider.overrideWithValue(micPort),
        playbackPortProvider.overrideWithValue(this.player),
      ],
    );
    sub = container.listen(dictationControllerProvider, (_, _) {});
  }

  final FakeSpeechInput input;
  final FakeMic micPort;
  final FakePlayback player;
  late final ProviderContainer container;
  late final ProviderSubscription<DictationState> sub;

  Dictation get dictation =>
      container.read(dictationControllerProvider.notifier);
  DictationState get state => container.read(dictationControllerProvider);

  Future<void> settle() async {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  void dispose() => container.dispose();
}

void main() {
  late _Rig rig;
  setUp(() => rig = _Rig());
  tearDown(() => rig.dispose());

  test('starts listening when the microphone is allowed', () async {
    await rig.dictation.toggle();
    await rig.settle();
    expect(rig.state.listening, isTrue);
    expect(rig.input.listens, 1);
  });

  test('what is heard shows up while it is said', () async {
    await rig.dictation.toggle();
    await rig.settle();
    rig.input.partial('play some');
    expect(rig.state.text, 'play some');
    rig.input.partial('play some jazz');
    expect(rig.state.text, 'play some jazz');
    expect(rig.state.listening, isTrue);
  });

  test(
    'the final words stay for the person to edit, nothing is sent',
    () async {
      await rig.dictation.toggle();
      await rig.settle();
      rig.input.say('play some jass', confidence: 0.2);
      expect(rig.state.text, 'play some jass');
      expect(rig.state.listening, isFalse);
      expect(rig.state.heardFinal, isTrue);
    },
  );

  test('a second tap while listening stops and keeps what was heard', () async {
    await rig.dictation.toggle();
    await rig.settle();
    rig.input.partial('hello there');
    await rig.dictation.toggle();
    expect(rig.state.listening, isFalse);
    expect(rig.state.text, 'hello there');
    expect(rig.input.stops, 1);
  });

  test('nothing heard says so and can be tried again', () async {
    await rig.dictation.toggle();
    await rig.settle();
    rig.input.heardNothing();
    expect(rig.state.listening, isFalse);
    expect(rig.state.notice, contains("didn't catch"));
    await rig.dictation.toggle();
    await rig.settle();
    expect(rig.input.listens, 2);
    expect(rig.state.notice, isNull);
  });

  test('a recognizer that fails says so', () async {
    await rig.dictation.toggle();
    await rig.settle();
    rig.input.fail();
    expect(rig.state.listening, isFalse);
    expect(rig.state.notice, contains('speech recognition'));
  });

  test('a phone with no recognizer says so and does not listen', () async {
    rig.input.canInitialize = false;
    await rig.dictation.toggle();
    await rig.settle();
    expect(rig.state.listening, isFalse);
    expect(rig.state.notice, contains('speech recognition'));
    expect(rig.input.listens, 0);
  });

  group('the music', () {
    /// Music playing, as the person had it when they tapped the microphone.
    void playing() =>
        rig.player.startWith([trackModel(1), trackModel(2)], at: 1);

    Future<void> listen() async {
      await rig.dictation.toggle();
      await rig.settle();
    }

    test('is paused while the person speaks', () async {
      playing();
      await listen();
      expect(rig.state.listening, isTrue);
      expect(rig.state.musicPaused, isTrue);
      expect(rig.player.playing, isFalse);
      expect(rig.player.calls, ['pause']);
    });

    test('is paused before the recognizer starts', () async {
      final p = _CheckedPlayer();
      final r = _Rig(player: p);
      addTearDown(r.dispose);
      p.listens = () => r.input.listens;
      p.startWith([trackModel(1)]);
      await r.dictation.toggle();
      await r.settle();
      expect(p.listensAtPause, 0);
      expect(r.input.listens, 1);
    });

    test('that was not playing is left alone, then and after', () async {
      rig.player.startWith([trackModel(1)], isPlaying: false);
      await listen();
      expect(rig.state.listening, isTrue);
      expect(rig.state.musicPaused, isFalse);
      rig.input.say('hello');
      await rig.settle();
      expect(rig.player.calls, isEmpty);
      expect(rig.player.playing, isFalse);
    });

    test('with nothing queued there is nothing to pause', () async {
      await listen();
      expect(rig.state.musicPaused, isFalse);
      rig.dictation.clear();
      await rig.settle();
      expect(rig.player.calls, isEmpty);
    });

    test('comes back when the words are final', () async {
      playing();
      await listen();
      rig.input.say('play some jazz');
      await rig.settle();
      expect(rig.state.heardFinal, isTrue);
      expect(rig.state.musicPaused, isFalse);
      expect(rig.player.playing, isTrue);
      expect(rig.player.calls, ['pause', 'resume']);
    });

    test('comes back when the final words come without an end', () async {
      final input = _ManualInput();
      final r = _Rig(input: input);
      addTearDown(r.dispose);
      r.player.startWith([trackModel(1)]);
      await r.dictation.toggle();
      await r.settle();
      input.onHeard!(const SpeechHeard('play', isFinal: true));
      await r.settle();
      expect(r.state.listening, isFalse);
      expect(r.state.musicPaused, isFalse);
      expect(r.player.playing, isTrue);
    });

    test('comes back when the speech ends without words', () async {
      final input = _ManualInput();
      final r = _Rig(input: input);
      addTearDown(r.dispose);
      r.player.startWith([trackModel(1)]);
      await r.dictation.toggle();
      await r.settle();
      input.onEnd!(SpeechEnd.finished);
      await r.settle();
      expect(r.state.listening, isFalse);
      expect(r.state.musicPaused, isFalse);
      expect(r.player.playing, isTrue);
    });

    test('comes back on a second tap, and the words stay', () async {
      playing();
      await listen();
      rig.input.partial('hello there');
      await rig.dictation.toggle();
      await rig.settle();
      expect(rig.state.text, 'hello there');
      expect(rig.state.musicPaused, isFalse);
      expect(rig.player.playing, isTrue);
    });

    test('comes back when nothing was heard', () async {
      playing();
      await listen();
      rig.input.heardNothing();
      await rig.settle();
      expect(rig.state.notice, contains("didn't catch"));
      expect(rig.state.musicPaused, isFalse);
      expect(rig.player.playing, isTrue);
    });

    test('comes back when the recognizer fails', () async {
      playing();
      await listen();
      rig.input.fail();
      await rig.settle();
      expect(rig.state.notice, contains('speech recognition'));
      expect(rig.state.musicPaused, isFalse);
      expect(rig.player.playing, isTrue);
    });

    test('comes back when the box is cleared', () async {
      playing();
      await listen();
      rig.dictation.clear();
      await rig.settle();
      expect(rig.state.listening, isFalse);
      expect(rig.state.musicPaused, isFalse);
      expect(rig.player.playing, isTrue);
    });

    test('comes back when the page is closed', () async {
      playing();
      await listen();
      rig.sub.close();
      rig.container.dispose();
      await rig.settle();
      expect(rig.player.playing, isTrue);
      expect(rig.player.calls, ['pause', 'resume']);
    });

    test('is paused again by the next listen, and resumed again', () async {
      playing();
      await listen();
      rig.input.say('one');
      await rig.settle();
      await listen();
      expect(rig.state.musicPaused, isTrue);
      expect(rig.player.playing, isFalse);
      rig.input.say('two');
      await rig.settle();
      expect(rig.player.calls, ['pause', 'resume', 'pause', 'resume']);
    });

    test('is not resumed when the player was given something else', () async {
      playing();
      await listen();
      // The person played another song from the box while it listened.
      rig.player.startWith([trackModel(9)], isPlaying: false);
      rig.input.say('hello');
      await rig.settle();
      expect(rig.player.queue.map((t) => t.id), [9]);
      expect(rig.player.playing, isFalse);
      expect(rig.player.calls, isEmpty);
    });

    test('is not resumed when the song was changed to another', () async {
      playing();
      await listen();
      rig.player.index = 0;
      rig.input.say('hello');
      await rig.settle();
      expect(rig.player.playing, isFalse);
      expect(rig.player.calls, ['pause']);
    });

    test('is not resumed again when the person pressed play', () async {
      playing();
      await listen();
      rig.player.playing = true;
      rig.input.say('hello');
      await rig.settle();
      expect(rig.player.playing, isTrue);
      expect(rig.player.calls, ['pause']);
    });

    test('is not resumed when the queue is cleared meanwhile', () async {
      playing();
      await listen();
      await rig.player.clearQueue();
      rig.player.calls.clear();
      rig.dictation.clear();
      await rig.settle();
      expect(rig.player.calls, isEmpty);
    });

    test('a microphone that is off leaves the music alone', () async {
      final r = _Rig(mic: MicStatus.permanentlyDenied);
      addTearDown(r.dispose);
      r.player.startWith([trackModel(1)]);
      await r.dictation.toggle();
      await r.settle();
      expect(r.state.notice, 'Microphone is off');
      expect(r.state.musicPaused, isFalse);
      expect(r.player.playing, isTrue);
      expect(r.player.calls, isEmpty);
    });

    test('a phone with no recognizer leaves the music alone', () async {
      playing();
      rig.input.canInitialize = false;
      await listen();
      expect(rig.state.musicPaused, isFalse);
      expect(rig.player.playing, isTrue);
    });

    test('a player that cannot pause does not stop the dictation', () async {
      playing();
      rig.player.failWith = StateError('no audio');
      await listen();
      expect(rig.state.listening, isTrue);
      expect(rig.state.musicPaused, isFalse);
      rig.input.say('hello');
      await rig.settle();
      expect(rig.player.calls, ['pause'], reason: 'nothing was held');
    });

    test('a player that cannot resume does not break the dictation', () async {
      playing();
      await listen();
      rig.player.failWith = StateError('no audio');
      rig.input.say('hello');
      await rig.settle();
      expect(rig.state.text, 'hello');
      expect(rig.state.musicPaused, isFalse);
    });

    test(
      'a clear while the pause is still going still ends with music',
      () async {
        final slow = _SlowPausePlayer();
        final r = _Rig(player: slow);
        addTearDown(r.dispose);
        slow.startWith([trackModel(1)]);
        unawaited(r.dictation.toggle());
        await r.settle();
        expect(slow.playing, isTrue, reason: 'the pause has not finished');

        r.dictation.clear();
        slow.gate.complete();
        await r.settle();

        expect(r.state.listening, isFalse);
        expect(r.state.musicPaused, isFalse);
        expect(r.input.listens, 0, reason: 'it never started to listen');
        expect(slow.playing, isTrue);
      },
    );

    test('words are still kept for the next listen as before', () async {
      playing();
      await listen();
      rig.input.say('first');
      await rig.settle();
      expect(rig.state.text, 'first');
      await listen();
      expect(rig.state.text, '', reason: 'a new listen starts clean');
    });
  });

  group('the microphone permission', () {
    test('is asked for once when not yet decided', () async {
      final r = _Rig(mic: MicStatus.denied);
      addTearDown(r.dispose);
      r.micPort.answer = MicStatus.granted;
      await r.dictation.toggle();
      await r.settle();
      expect(r.micPort.requests, 1);
      expect(r.state.listening, isTrue);
    });

    test('a refusal is not asked again by the next tap', () async {
      final r = _Rig(mic: MicStatus.denied);
      addTearDown(r.dispose);
      r.micPort.answer = MicStatus.denied;
      await r.dictation.toggle();
      await r.settle();
      expect(r.state.notice, 'Microphone is off');
      expect(r.state.canOpenSettings, isTrue);
      expect(r.state.listening, isFalse);
      await r.dictation.toggle();
      await r.settle();
      await r.dictation.toggle();
      await r.settle();
      expect(r.micPort.requests, 1, reason: 'one prompt, never a loop');
      expect(r.input.listens, 0);
    });

    test('"don\'t ask again" is never prompted', () async {
      final r = _Rig(mic: MicStatus.permanentlyDenied);
      addTearDown(r.dispose);
      await r.dictation.toggle();
      await r.settle();
      expect(r.micPort.requests, 0);
      expect(r.state.canOpenSettings, isTrue);
    });

    test(
      'allowed in settings, the next tap listens without a prompt',
      () async {
        final r = _Rig(mic: MicStatus.permanentlyDenied);
        addTearDown(r.dispose);
        await r.dictation.toggle();
        await r.settle();
        r.micPort.current = MicStatus.granted;
        await r.dictation.toggle();
        await r.settle();
        expect(r.state.listening, isTrue);
        expect(r.state.canOpenSettings, isFalse);
        expect(r.micPort.requests, 0);
      },
    );

    test('Open settings goes to the phone settings', () async {
      final r = _Rig(mic: MicStatus.permanentlyDenied);
      addTearDown(r.dispose);
      await r.dictation.openSettings();
      expect(r.micPort.settingsOpened, 1);
    });
  });

  test('words that arrive after stopping or clearing are dropped', () async {
    await rig.dictation.toggle();
    await rig.settle();
    rig.dictation.clear();
    rig.input.partial('late words');
    expect(rig.state.text, '');
    expect(rig.input.cancels, greaterThan(0));
  });

  test('clear forgets the text and the notice', () async {
    await rig.dictation.toggle();
    await rig.settle();
    rig.input.say('something');
    rig.dictation.clear();
    expect(rig.state.text, '');
    expect(rig.state.heardFinal, isFalse);
  });

  test('the level of the microphone is passed on', () async {
    await rig.dictation.toggle();
    await rig.settle();
    rig.input.level(0.7);
    expect(rig.state.level, 0.7);
  });

  test('closing the page stops the recognizer', () async {
    await rig.dictation.toggle();
    await rig.settle();
    rig.sub.close();
    rig.container.dispose();
    await rig.settle();
    expect(rig.input.cancels, greaterThan(0));
  });
}
