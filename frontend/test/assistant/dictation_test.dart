import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/dictation.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

import 'fake_voice.dart';

class _Rig {
  _Rig({MicStatus mic = MicStatus.granted}) : micPort = FakeMic(mic) {
    container = ProviderContainer(
      overrides: [
        speechInputProvider.overrideWithValue(input),
        micPermissionProvider.overrideWithValue(micPort),
      ],
    );
    sub = container.listen(dictationControllerProvider, (_, _) {});
  }

  final input = FakeSpeechInput();
  final FakeMic micPort;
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
