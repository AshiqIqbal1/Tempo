import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

import 'fake_playback.dart';
import 'fake_voice.dart';
import 'support.dart';

// The audio focus sequence seen on the phone, played with the timings of the
// app scaled down by ten (the phone's 1.5 s window is 150 ms here, a quiet
// listen of 2 s is 200 ms, the 400 ms wait before listening again is 40 ms).
//
// On the phone the speech service asks for the focus when it starts a session,
// keeps it until the session ends (2 s for a quiet one, as long as the person
// talks otherwise), and abandons it then. That is independent of when the app
// hears that its listen ended, which is what these tests keep apart.

class _Service implements SpeechInput {
  _Service(this.audio);

  final FakeVoiceAudio audio;

  /// When the service asks for the focus, after its session started.
  Duration grabAfter = const Duration(milliseconds: 10);

  /// How long a quiet session lasts.
  Duration hold = const Duration(milliseconds: 200);

  /// When the app is told its listen ended, if that is sooner than the session
  /// does. A stale status from the last session does this.
  Duration? endAfter;

  /// How long the plugin's listen call takes to return.
  Duration startDelay = Duration.zero;

  /// Whether the service lets go of its session at once when it is cancelled.
  bool cancelReleases = true;

  /// Another app took the audio while the session ran: when the service lets
  /// go, the focus does not come back to the app.
  bool otherAppHolds = false;

  int listens = 0;
  int overlaps = 0;
  int cancels = 0;

  _Session? _live;
  void Function(SpeechHeard)? _onHeard;
  void Function(SpeechEnd)? _onEnd;

  bool get busy => _live != null;

  @override
  Future<bool> initialize() async => true;

  @override
  Future<void> listen({
    required void Function(SpeechHeard heard) onHeard,
    required void Function(SpeechEnd end) onEnd,
    void Function(double level)? onLevel,
    Duration pauseTolerance = Duration.zero,
    bool Function(String words)? actNow,
  }) async {
    listens++;
    if (_live != null) {
      // The service still counts the old session: the new one is turned away.
      overlaps++;
      onEnd(SpeechEnd.failed);
      return;
    }
    _onHeard = onHeard;
    _onEnd = onEnd;
    final session = _live = _Session();
    if (startDelay > Duration.zero) await Future<void>.delayed(startDelay);
    if (_live != session) return;
    session.timers.add(Timer(grabAfter, audio.takeAudio));
    if (endAfter != null) session.timers.add(Timer(endAfter!, _end));
    session.timers.add(
      Timer(hold, () {
        _end();
        _release();
      }),
    );
  }

  void _end() {
    final end = _onEnd;
    _onEnd = null;
    end?.call(SpeechEnd.nothingHeard);
  }

  /// The person says [text]; the service lets go [lag] later.
  void say(String text, {Duration lag = Duration.zero}) {
    _onHeard?.call(SpeechHeard(text, isFinal: true, confidence: 0.9));
    final end = _onEnd;
    _onEnd = null;
    end?.call(SpeechEnd.finished);
    final session = _live;
    if (session != null) session.timers.add(Timer(lag, _release));
  }

  void _release([_Session? only]) {
    final session = _live;
    if (session == null || (only != null && only != session)) return;
    for (final t in session.timers) {
      t.cancel();
    }
    _live = null;
    if (!otherAppHolds) audio.giveAudioBack();
  }

  @override
  Future<void> cancel() async {
    cancels++;
    _onEnd = null;
    _onHeard = null;
    final session = _live;
    if (cancelReleases) Timer.run(() => _release(session));
  }

  @override
  Future<void> stop() => cancel();
}

class _Session {
  final timers = <Timer>[];
}

const _timings = VoiceTimings(
  recognizerGrab: Duration(milliseconds: 150),
  focusReturn: Duration(milliseconds: 150),
  quickEnd: Duration(milliseconds: 100),
  retry: Duration(milliseconds: 40),
  retryCap: Duration(milliseconds: 160),
  confirmWait: Duration(milliseconds: 400),
  duckRelease: Duration(milliseconds: 20),
);

class _Rig {
  _Rig([VoiceTimings timings = _timings]) {
    client.autoFinish = true;
    service = _Service(audio);
    container = ProviderContainer(
      overrides: [
        assistantBackendProvider.overrideWithValue(backend),
        playbackPortProvider.overrideWithValue(player),
        assistantScopeProvider.overrideWithValue('test|ana'),
        assistantStorageProvider.overrideWithValue(MemoryAssistantStorage()),
        deviceOfflineProvider.overrideWith((ref) => Stream.value(false)),
        speechInputProvider.overrideWithValue(service),
        speechClientProvider.overrideWithValue(client),
        micPermissionProvider.overrideWithValue(FakeMic(MicStatus.granted)),
        voiceAudioProvider.overrideWithValue(audio),
        voiceTimingsProvider.overrideWithValue(timings),
        assistantTimingsProvider.overrideWithValue(const AssistantTimings()),
      ],
    );
    container.listen(chatControllerProvider, (_, _) {});
    container.listen(voiceControllerProvider, (_, _) {});
  }

  final backend = FakeAssistantBackend();
  final player = FakePlayback();
  final client = FakeSpeechClient();
  final audio = FakeVoiceAudio();
  late final _Service service;
  late final ProviderContainer container;

  VoiceController get voice => container.read(voiceControllerProvider.notifier);
  VoiceState get state => container.read(voiceControllerProvider);
  OrbPhase get phase => state.orb.phase;

  Future<void> open() async {
    await voice.start();
    await wait(1);
  }

  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  void dispose() => container.dispose();
}

void main() {
  late _Rig rig;
  tearDown(() => rig.dispose());

  group('the speech service takes the focus for its own session', () {
    test('quiet listens one after the other all survive', () async {
      // 19:05 to 19:06 in the log: 2 s of focus held, 0.4 s apart.
      rig = _Rig();
      await rig.open();
      await rig.wait(1000);

      expect(rig.phase, OrbPhase.listening);
      expect(rig.service.listens, greaterThan(3));
    });

    test('a session that outlives the end the app was told of is not '
        'another app', () async {
      // The app hears "nothing heard" 30 ms in, while the service keeps the
      // focus for 200 ms. The 150 ms the app waits for the focus to come
      // back runs out first.
      rig = _Rig();
      rig.service.endAfter = const Duration(milliseconds: 30);
      await rig.open();
      await rig.wait(900);

      expect(
        rig.state.orb.reason,
        isNot(PauseReason.audioTaken),
        reason: 'the service gave the focus back; nobody else took it',
      );
      expect(rig.phase, OrbPhase.listening);
    });

    test('a new listen never starts while the last session holds the '
        'focus', () async {
      // The log at 06:03.6 and 06:04.8: a second request while the first was
      // still held. A long wait for the focus keeps this about the overlap
      // alone.
      rig = _Rig(
        const VoiceTimings(
          recognizerGrab: Duration(milliseconds: 150),
          focusReturn: Duration(seconds: 10),
          quickEnd: Duration(milliseconds: 100),
          retry: Duration(milliseconds: 40),
          retryCap: Duration(milliseconds: 160),
        ),
      );
      rig.service.endAfter = const Duration(milliseconds: 30);
      await rig.open();
      await rig.wait(900);

      expect(rig.service.overlaps, 0, reason: 'no listen turned away as busy');
      expect(rig.phase, OrbPhase.listening);
    });

    test('a session that starts late is still its own', () async {
      // The plugin takes longer to start than the window for the service's
      // request (the 2.6 to 2.9 s gaps in the log).
      rig = _Rig();
      rig.service.startDelay = const Duration(milliseconds: 300);
      await rig.open();
      await rig.wait(700);

      expect(rig.state.orb.reason, isNot(PauseReason.audioTaken));
      expect(rig.phase, OrbPhase.listening);
    });

    test('a command in between, with a spoken reply, goes through', () async {
      rig = _Rig();
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      await rig.wait(60);
      rig.service.say('play munbe vaa', lag: const Duration(milliseconds: 60));
      await rig.wait(900);

      expect(rig.client.spoken, ['Playing Munbe Vaa']);
      expect(rig.state.orb.reason, isNot(PauseReason.audioTaken));
      expect(rig.phase, OrbPhase.listening);
      expect(rig.service.listens, greaterThan(2));
    });
  });

  group('another app still stops voice mode', () {
    test('a call that takes the audio while a reply is spoken', () async {
      rig = _Rig();
      rig.client.autoFinish = false;
      rig.backend.resolver = (_) => songResolution();
      await rig.open();
      await rig.wait(60);
      rig.service.say('play munbe vaa');
      await rig.wait(300);
      expect(rig.client.speaking, isTrue);

      rig.audio.takeAudio();
      await rig.wait(5);

      expect(rig.phase, OrbPhase.paused);
      expect(rig.state.orb.reason, PauseReason.audioTaken);
    });

    test('a call that arrives during a listen and does not go', () async {
      // The service lets go when its session ends, and the focus goes to the
      // call, not back to the app.
      rig = _Rig();
      rig.service.otherAppHolds = true;
      await rig.open();
      await rig.wait(700);

      expect(rig.phase, OrbPhase.paused);
      expect(rig.state.orb.reason, PauseReason.audioTaken);
      final listens = rig.service.listens;
      await rig.wait(400);
      expect(rig.service.listens, listens, reason: 'nothing listens on');
    });

    test('another music app that takes the audio for good', () async {
      rig = _Rig();
      await rig.open();
      rig.audio.takeAudioForGood();
      await rig.wait(5);

      expect(rig.phase, OrbPhase.paused);
      expect(rig.state.orb.reason, PauseReason.audioTaken);
    });

    test('a prompt that takes the audio between two listens', () async {
      rig = _Rig();
      rig.service.endAfter = const Duration(milliseconds: 30);
      await rig.open();
      await rig.wait(300);
      // Wait for a moment with the focus held and no session running.
      while (rig.service.busy) {
        await rig.wait(5);
      }
      rig.audio.takeAudio();
      await rig.wait(400);

      expect(rig.phase, OrbPhase.paused);
      expect(rig.state.orb.reason, PauseReason.audioTaken);
    });
  });
}
