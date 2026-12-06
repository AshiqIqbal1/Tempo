import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:tempo/src/assistant/call_mic.dart';
import 'package:tempo/src/assistant/device_voice.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

import 'fake_call_mic.dart';
import 'phone_recognizer.dart';

// The video call microphone in SpeechToTextInput: which mode a listen uses,
// the one retry in the old mode when the recognizer will not take the supplied
// audio, and the microphone being let go on every way a listen can end. The
// classic mode is the real speech_to_text plugin over its channel
// (PhoneRecognizer); the video call mode is FakeCallMic. What only a phone can
// say is whether a real recognizer accepts the audio.

class _Rig {
  _Rig(
    this.async, {
    this.enabled = true,
    CallMicStart answer = CallMicStart.started,
    bool withMic = true,
  }) {
    phone = PhoneRecognizer(
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger,
    )..install();
    mic = FakeCallMic(answer: answer);
    input = SpeechToTextInput(
      SpeechToText.withMethodChannel(),
      withMic
          ? CallMicMode(mic: mic, enabled: () => enabled, log: logs.add)
          : null,
    );
  }

  final FakeAsync async;
  bool enabled;
  late final PhoneRecognizer phone;
  late final FakeCallMic mic;
  late final SpeechToTextInput input;
  final heard = <SpeechHeard>[];
  final ends = <SpeechEnd>[];
  final levels = <double>[];
  final logs = <String>[];

  void settle() => async.flushMicrotasks();

  void wait(int ms) => async.elapse(Duration(milliseconds: ms));

  void init() {
    unawaited(input.initialize());
    settle();
  }

  void listen() {
    unawaited(
      input.listen(onHeard: heard.add, onEnd: ends.add, onLevel: levels.add),
    );
    settle();
  }

  void stop() {
    unawaited(input.stop());
    settle();
  }

  void cancel() {
    unawaited(input.cancel());
    settle();
  }

  void close() {
    cancel();
    wait(10000);
    phone.uninstall();
  }

  List<String> get texts => heard.map((h) => h.text).toList();
}

void _scenario(
  String name,
  void Function(_Rig r) body, {
  bool enabled = true,
  CallMicStart answer = CallMicStart.started,
  bool withMic = true,
}) {
  test(name, () {
    fakeAsync((async) {
      final rig = _Rig(
        async,
        enabled: enabled,
        answer: answer,
        withMic: withMic,
      );
      body(rig);
      rig.close();
    });
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('which mode a listen uses', () {
    _scenario('the video call microphone when it is on and can start', (r) {
      r.init();
      r.listen();
      expect(r.mic.starts, 1);
      expect(r.phone.listens, 0);
      expect(r.mic.held, isTrue);
      expect(r.logs, ['tempo-mic: mode=video_call']);
    });

    _scenario('the old way when the Settings switch is off', (r) {
      r.init();
      r.listen();
      expect(r.mic.starts, 0);
      expect(r.phone.listens, 1);
      expect(r.mic.held, isFalse);
      expect(r.logs, ['tempo-mic: mode=classic reason=setting_off']);
    }, enabled: false);

    _scenario('the switch is read again at every listen', (r) {
      r.enabled = false;
      r.init();
      r.listen();
      expect(r.phone.listens, 1);
      r.cancel();
      r.enabled = true;
      r.listen();
      expect(r.mic.starts, 1);
      expect(r.mic.held, isTrue);
      r.cancel();
      r.enabled = false;
      r.listen();
      expect(r.mic.starts, 1);
      expect(r.phone.listens, 2);
    });

    _scenario('the old way when the app has no video call microphone', (r) {
      r.init();
      r.listen();
      expect(r.phone.listens, 1);
    }, withMic: false);

    for (final why in {
      CallMicStart.belowApi33: 'below_api_33',
      CallMicStart.micUnavailable: 'mic_unavailable',
      CallMicStart.noService: 'no_service',
      CallMicStart.failed: 'start_failed',
    }.entries) {
      _scenario(
        'the old way in the same listen when it says ${why.key.name}',
        (r) {
          r.init();
          r.listen();
          expect(r.mic.starts, 1);
          expect(r.phone.listens, 1);
          expect(r.mic.held, isFalse);
          expect(r.logs, ['tempo-mic: mode=classic reason=${why.value}']);
          r.phone.partial('hello');
          r.settle();
          expect(r.texts, ['hello']);
        },
        answer: why.key,
      );
    }

    _scenario('the old way when the start throws', (r) {
      r.mic.startThrows = true;
      r.init();
      r.listen();
      expect(r.phone.listens, 1);
      expect(r.logs, ['tempo-mic: mode=classic reason=start_failed']);
    });

    _scenario(
      'a failed start is remembered, so it is not tried again',
      (r) {
        r.init();
        r.listen();
        r.cancel();
        r.listen();
        r.cancel();
        r.listen();
        expect(r.mic.starts, 1);
        expect(r.phone.listens, 3);
        expect(r.logs.last, 'tempo-mic: mode=classic reason=session_failed');
      },
      answer: CallMicStart.micUnavailable,
    );

    _scenario('asks the microphone for the same pauses the old way uses', (r) {
      r.init();
      r.listen();
      expect(r.mic.pauseFor, const Duration(seconds: 2));
      expect(r.mic.listenFor, const Duration(seconds: 30));
    });
  });

  group('what the listener hears in the video call mode', () {
    _scenario('partial words, then a final, then one end', (r) {
      r.init();
      r.listen();
      r.mic.partial('play');
      r.mic.partial('play some');
      r.mic.finishWith('play something');
      r.settle();
      expect(r.texts, ['play', 'play some', 'play something']);
      expect(r.heard.last.isFinal, isTrue);
      expect(r.heard.last.confidence, closeTo(0.9, 1e-9));
      expect(r.ends, [SpeechEnd.finished]);
      expect(r.mic.held, isFalse);
    });

    _scenario('words after a pause are joined to what came before', (r) {
      r.init();
      r.listen();
      r.mic.intermediate('play');
      r.mic.partial('something');
      r.mic.finishWith('something');
      r.settle();
      expect(r.heard.last.text, 'play something');
      expect(r.heard.last.segments, ['play', 'something']);
    });

    _scenario('a missing confidence is said as zero', (r) {
      r.init();
      r.listen();
      r.mic.partial('hello', confidence: -1);
      r.settle();
      expect(r.heard.single.confidence, 0);
    });

    _scenario('the level is the same 0 to 1 the old way gives', (r) {
      r.init();
      r.listen();
      r.mic.level(-2);
      r.mic.level(4);
      r.mic.level(10);
      r.mic.level(30);
      expect(r.levels, [0.0, 0.5, 1.0, 1.0]);
    });

    _scenario('the recognizer going quiet with words delivers them', (r) {
      r.init();
      r.listen();
      r.mic.partial('pause the music');
      r.mic.finishEmpty();
      r.wait(2000);
      expect(r.ends, [SpeechEnd.finished]);
      expect(r.heard.last.text, 'pause the music');
      expect(r.heard.last.isFinal, isTrue);
    });

    _scenario('silence ends with nothing heard', (r) {
      r.init();
      r.listen();
      r.mic.finishEmpty();
      r.settle();
      expect(r.ends, [SpeechEnd.nothingHeard]);
      expect(r.mic.held, isFalse);
    });

    _scenario('no match is not a failure and is not retried', (r) {
      r.init();
      r.listen();
      r.mic.error('error_no_match');
      r.settle();
      expect(r.ends, [SpeechEnd.nothingHeard]);
      expect(r.phone.listens, 0);
    });

    _scenario('stop asks the microphone to finish, not the plugin', (r) {
      r.init();
      r.listen();
      r.mic.partial('hello');
      r.stop();
      expect(r.mic.stops, 1);
      expect(r.phone.stops, 0);
      r.mic.finishWith('hello');
      r.settle();
      expect(r.ends, [SpeechEnd.finished]);
      expect(r.mic.held, isFalse);
    });
  });

  group('the one retry in the old mode', () {
    for (final msg in [
      'error_audio_error',
      'error_client',
      'error_server',
      'error_server_disconnected',
    ]) {
      _scenario('$msg before any words listens again the old way', (r) {
        r.init();
        r.listen();
        r.mic.error(msg);
        r.settle();
        // Same listen: the listener was told nothing and is not ended.
        expect(r.ends, isEmpty);
        expect(r.phone.listens, 1);
        expect(r.mic.cancels, greaterThanOrEqualTo(1));
        expect(r.mic.held, isFalse);
        expect(r.logs, [
          'tempo-mic: mode=video_call',
          'tempo-mic: fallback=classic reason=rejected error=$msg',
        ]);
        r.phone.partial('hello');
        r.phone.finalWords('hello there');
        r.settle();
        expect(r.texts.last, 'hello there');
        expect(r.heard.last.isFinal, isTrue);
        expect(r.ends, [SpeechEnd.finished]);
      });
    }

    _scenario('it is remembered, so the next listen starts the old way', (r) {
      r.init();
      r.listen();
      r.mic.error('error_audio_error');
      r.settle();
      r.phone.error('error_no_match');
      r.settle();
      r.cancel();
      r.listen();
      expect(r.mic.starts, 1);
      expect(r.phone.listens, 2);
      expect(r.logs.last, 'tempo-mic: mode=classic reason=session_failed');
    });

    _scenario('only once: the old mode failing too ends the listen', (r) {
      r.init();
      r.listen();
      r.mic.error('error_client');
      r.settle();
      expect(r.phone.listens, 1);
      r.phone.error('error_audio_error');
      r.settle();
      r.wait(100);
      expect(r.phone.listens, 1);
      expect(r.mic.starts, 1);
      expect(r.ends.length, 1);
    });

    _scenario('words already heard mean the audio works: no retry', (r) {
      r.init();
      r.listen();
      r.mic.partial('play');
      r.mic.error('error_server');
      r.settle();
      expect(r.phone.listens, 0);
      expect(r.mic.starts, 1);
      // Ended the way the old way ends on this error.
      expect(r.ends, [SpeechEnd.failed]);
      expect(r.heard.last.text, 'play');
      // Not a rejection, so the next listen may use it again.
      r.listen();
      expect(r.mic.starts, 2);
    });

    _scenario('an error that is not about the audio is not retried', (r) {
      r.init();
      r.listen();
      r.mic.error('error_network');
      r.settle();
      expect(r.phone.listens, 0);
      expect(r.ends, [SpeechEnd.failed]);
      expect(r.mic.held, isFalse);
    });

    _scenario('cancelling during the retry ends it for good', (r) {
      r.init();
      r.listen();
      r.mic.error('error_client');
      r.settle();
      r.cancel();
      expect(r.phone.cancels, 1);
      r.phone.finalWords('late');
      r.settle();
      expect(r.heard, isEmpty);
      expect(r.ends, isEmpty);
    });
  });

  group('the microphone is let go', () {
    _scenario('after a sentence', (r) {
      r.init();
      r.listen();
      r.mic.finishWith('hi');
      r.settle();
      expect(r.mic.held, isFalse);
      expect(r.mic.cancels, greaterThanOrEqualTo(1));
    });

    _scenario('after nothing was heard', (r) {
      r.init();
      r.listen();
      r.mic.finishEmpty();
      r.settle();
      expect(r.mic.held, isFalse);
      expect(r.mic.cancels, greaterThanOrEqualTo(1));
    });

    _scenario('after an error', (r) {
      r.init();
      r.listen();
      r.mic.error('error_network');
      r.settle();
      expect(r.mic.held, isFalse);
      expect(r.mic.cancels, greaterThanOrEqualTo(1));
    });

    _scenario('on cancel', (r) {
      r.init();
      r.listen();
      r.mic.partial('half a sentence');
      r.cancel();
      expect(r.mic.held, isFalse);
      expect(r.mic.cancels, 1);
      expect(r.phone.cancels, 0);
      // Nothing is delivered after a cancel.
      r.mic.partial('ghost');
      r.mic.finishWith('ghost');
      r.settle();
      expect(r.texts, ['half a sentence']);
      expect(r.ends, isEmpty);
    });

    _scenario('on cancel while the microphone is still starting', (r) {
      r.mic.startGate = Completer<CallMicStart>();
      r.init();
      r.listen();
      r.cancel();
      r.mic.startGate!.complete(CallMicStart.started);
      r.settle();
      expect(r.mic.held, isFalse);
      expect(r.phone.listens, 0);
      expect(r.ends, isEmpty);
    });

    _scenario('when the start was refused while it was cancelled', (r) {
      r.mic.startGate = Completer<CallMicStart>();
      r.init();
      r.listen();
      r.cancel();
      r.mic.startGate!.complete(CallMicStart.noService);
      r.settle();
      // The listen was abandoned: the old way is not started either.
      expect(r.phone.listens, 0);
      expect(r.ends, isEmpty);
    });

    _scenario('a listen started again lets the earlier one go first', (r) {
      r.init();
      r.listen();
      r.mic.partial('one');
      r.listen();
      expect(r.mic.starts, 2);
      expect(r.mic.cancels, greaterThanOrEqualTo(1));
      expect(r.mic.held, isTrue);
    });

    _scenario('the old way never touches the microphone port', (r) {
      r.init();
      r.listen();
      r.cancel();
      expect(r.mic.cancels, 0);
      expect(r.mic.stops, 0);
    }, enabled: false);

    _scenario('stop in the old way goes to the plugin', (r) {
      r.init();
      r.listen();
      r.stop();
      expect(r.phone.stops, 1);
      expect(r.mic.stops, 0);
    }, enabled: false);
  });

  group('callMicRejected', () {
    test('is true for the errors a refused audio source gives', () {
      for (final e in [
        'error_audio_error',
        'error_client',
        'error_server',
        'error_server_disconnected',
      ]) {
        expect(callMicRejected(e), isTrue, reason: e);
      }
    });

    test('is false for everything else', () {
      for (final e in [
        'error_no_match',
        'error_speech_timeout',
        'error_busy',
        'error_network',
        'error_network_timeout',
        'error_permission',
        'error_language_not_supported',
        'error_too_many_requests',
        'error_unknown (99)',
        '',
      ]) {
        expect(callMicRejected(e), isFalse, reason: e);
      }
    });
  });

  group('NativeCallMic over its channel', () {
    const channel = MethodChannel('tempo/call_mic');
    late List<MethodCall> calls;
    late Object? Function(MethodCall) reply;

    setUp(() {
      calls = [];
      reply = (_) => 'started';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return reply(call);
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    Future<void> fromPhone(String method, Object? args) async {
      final data = const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, args),
      );
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage('tempo/call_mic', data, (_) {});
    }

    CallMicListener listener(List<String> log) => CallMicListener(
      onResult: (r) => log.add(
        'result ${r.words} ${r.confidence} final=${r.isFinal} '
        'segment=${r.segmentDone}',
      ),
      onStatus: (s) => log.add('status $s'),
      onError: (e) => log.add('error $e'),
      onLevel: (l) => log.add('level $l'),
    );

    test('start sends the pauses and reads the answer', () async {
      final mic = NativeCallMic();
      final r = await mic.start(
        listener: listener([]),
        pauseFor: const Duration(seconds: 2),
        listenFor: const Duration(seconds: 30),
      );
      expect(r, CallMicStart.started);
      expect(calls.single.method, 'start');
      expect(calls.single.arguments, {
        'pauseForMs': 2000,
        'listenForMs': 30000,
      });
    });

    test('each answer of the phone is read', () async {
      final mic = NativeCallMic();
      final expected = {
        'started': CallMicStart.started,
        'below_api_33': CallMicStart.belowApi33,
        'mic_unavailable': CallMicStart.micUnavailable,
        'no_service': CallMicStart.noService,
        'failed': CallMicStart.failed,
        'something new': CallMicStart.failed,
      };
      for (final e in expected.entries) {
        reply = (_) => e.key;
        final r = await mic.start(
          listener: listener([]),
          pauseFor: Duration.zero,
          listenFor: Duration.zero,
        );
        expect(r, e.value, reason: e.key);
      }
    });

    test('an answer that is not text is a failure', () async {
      reply = (_) => 7;
      final r = await NativeCallMic().start(
        listener: listener([]),
        pauseFor: Duration.zero,
        listenFor: Duration.zero,
      );
      expect(r, CallMicStart.failed);
    });

    test('a phone with no such channel is a failure, not a crash', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      final mic = NativeCallMic();
      final r = await mic.start(
        listener: listener([]),
        pauseFor: Duration.zero,
        listenFor: Duration.zero,
      );
      expect(r, CallMicStart.failed);
      await mic.stop();
      await mic.cancel();
    });

    test('an error from the phone is a failure', () async {
      reply = (_) => throw PlatformException(code: 'boom');
      final r = await NativeCallMic().start(
        listener: listener([]),
        pauseFor: Duration.zero,
        listenFor: Duration.zero,
      );
      expect(r, CallMicStart.failed);
    });

    test('what the phone sends reaches the listener', () async {
      final log = <String>[];
      final mic = NativeCallMic();
      await mic.start(
        listener: listener(log),
        pauseFor: Duration.zero,
        listenFor: Duration.zero,
      );
      await fromPhone('result', {
        'words': 'hello',
        'confidence': 0.8,
        'final': false,
        'segmentDone': true,
      });
      await fromPhone('result', {'words': 'x', 'final': true});
      await fromPhone('status', 'done');
      await fromPhone('error', 'error_client');
      await fromPhone('level', 3.5);
      expect(log, [
        'result hello 0.8 final=false segment=true',
        'result x -1.0 final=true segment=false',
        'status done',
        'error error_client',
        'level 3.5',
      ]);
    });

    test('a malformed message is ignored', () async {
      final log = <String>[];
      final mic = NativeCallMic();
      await mic.start(
        listener: listener(log),
        pauseFor: Duration.zero,
        listenFor: Duration.zero,
      );
      await fromPhone('result', 'not a map');
      await fromPhone('result', {'confidence': 1});
      await fromPhone('status', 4);
      await fromPhone('error', null);
      await fromPhone('level', 'loud');
      await fromPhone('unknown', 1);
      expect(log, isEmpty);
    });

    test('nothing reaches the listener after cancel', () async {
      final log = <String>[];
      final mic = NativeCallMic();
      await mic.start(
        listener: listener(log),
        pauseFor: Duration.zero,
        listenFor: Duration.zero,
      );
      await mic.cancel();
      expect(calls.last.method, 'cancel');
      await fromPhone('result', {'words': 'late', 'final': true});
      await fromPhone('status', 'done');
      expect(log, isEmpty);
    });

    test('stop and cancel are sent to the phone', () async {
      final mic = NativeCallMic();
      await mic.start(
        listener: listener([]),
        pauseFor: Duration.zero,
        listenFor: Duration.zero,
      );
      await mic.stop();
      await mic.cancel();
      expect(calls.map((c) => c.method), ['start', 'stop', 'cancel']);
    });
  });
}
