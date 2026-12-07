import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/wake_word_android.dart';

class _FakeMic implements WakeMic {
  final events = <String>[];
  Object? prepareError;
  Object? startError;
  Completer<void>? stopGate;
  late final StreamController<Uint8List> _audio =
      StreamController<Uint8List>.broadcast(
        onCancel: () => events.add('audio.cancel'),
      );

  @override
  Future<String> prepareModel() async {
    events.add('prepare');
    if (prepareError != null) throw prepareError!;
    return '/models/wake';
  }

  @override
  Future<WakeMicInfo> start() async {
    events.add('start');
    if (startError != null) throw startError!;
    return const WakeMicInfo(source: 'voice_communication');
  }

  @override
  Stream<Uint8List> get audio => _audio.stream;

  @override
  Future<void> stop() async {
    events.add('stop');
    final gate = stopGate;
    if (gate != null) await gate.future;
    events.add('released');
  }

  void chunk(List<int> bytes) => _audio.add(Uint8List.fromList(bytes));
  void audioError() => _audio.addError(StateError('audio died'));
}

class _FakeEngine implements WakeEngine {
  Object? loadError;
  String? loadedFrom;
  final fed = <int>[];
  int resets = 0;
  int disposes = 0;
  final _hits = StreamController<void>.broadcast();

  @override
  Future<void> load(String modelDir) async {
    if (loadError != null) throw loadError!;
    loadedFrom = modelDir;
  }

  @override
  void feed(Uint8List pcm16) => fed.add(pcm16.length);

  @override
  Stream<void> get hits => _hits.stream;

  @override
  void reset() => resets++;

  @override
  Future<void> dispose() async => disposes++;

  void hit() => _hits.add(null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _FakeMic mic;
  late _FakeEngine engine;
  late SherpaWakeWord detector;

  setUp(() {
    mic = _FakeMic();
    engine = _FakeEngine();
    detector = SherpaWakeWord(mic: mic, engine: engine);
  });

  group('loading', () {
    test('it is supported where it has a microphone and an engine', () {
      expect(detector.supported, isTrue);
    });

    test('it unpacks the model, then loads it from there', () async {
      expect(await detector.load(), isTrue);
      expect(mic.events, ['prepare']);
      expect(engine.loadedFrom, '/models/wake');
    });

    test(
      'a model that cannot be unpacked is a failed load, not a crash',
      () async {
        mic.prepareError = PlatformException(code: 'missing');
        expect(await detector.load(), isFalse);
        expect(engine.loadedFrom, isNull);
      },
    );

    test('an engine that cannot load is a failed load, not a crash', () async {
      engine.loadError = StateError('no library for this phone');
      expect(await detector.load(), isFalse);
    });
  });

  group('listening', () {
    setUp(() async => detector.load());

    test('the microphone audio goes to the engine', () async {
      await detector.start();
      mic
        ..chunk(List.filled(3200, 1))
        ..chunk(List.filled(3200, 2));
      await Future<void>.delayed(Duration.zero);
      expect(engine.fed, [3200, 3200]);
    });

    test('a hit from the engine is a detection', () async {
      final seen = <int>[];
      detector.detections.listen((_) => seen.add(1));
      await detector.start();
      engine.hit();
      await Future<void>.delayed(Duration.zero);
      expect(seen, [1]);
    });

    test('a hit that arrives after stop is dropped', () async {
      final seen = <int>[];
      detector.detections.listen((_) => seen.add(1));
      await detector.start();
      await detector.stop();
      engine.hit();
      await Future<void>.delayed(Duration.zero);
      expect(seen, isEmpty);
    });

    test('a hit before start is dropped', () async {
      final seen = <int>[];
      detector.detections.listen((_) => seen.add(1));
      engine.hit();
      await Future<void>.delayed(Duration.zero);
      expect(seen, isEmpty);
    });

    test('stop stops the audio first, then waits for the microphone to '
        'be let go', () async {
      await detector.start();
      final gate = mic.stopGate = Completer<void>();
      var stopped = false;
      final stopping = detector.stop().then((_) => stopped = true);
      await Future<void>.delayed(Duration.zero);
      expect(stopped, isFalse, reason: 'the microphone is not yet released');
      gate.complete();
      await stopping;
      expect(mic.events, [
        'prepare',
        'start',
        'audio.cancel',
        'stop',
        'released',
      ]);
    });

    test('audio that comes after stop is not fed to the engine', () async {
      await detector.start();
      await detector.stop();
      mic.chunk(List.filled(3200, 1));
      await Future<void>.delayed(Duration.zero);
      expect(engine.fed, isEmpty);
    });

    test('the engine starts each wait with a clean slate', () async {
      await detector.start();
      final first = engine.resets;
      await detector.stop();
      await detector.start();
      expect(engine.resets, greaterThan(first));
    });

    test('a microphone that will not start is an error from start', () async {
      mic.startError = PlatformException(code: 'busy');
      await expectLater(detector.start(), throwsA(isA<PlatformException>()));
      await detector.stop();
      expect(mic.events.last, anyOf('stop', 'released', 'start'));
    });

    test('audio that fails mid-way is an error on the detections', () async {
      final errors = <Object>[];
      detector.detections.listen((_) {}, onError: errors.add);
      await detector.start();
      mic.audioError();
      await Future<void>.delayed(Duration.zero);
      expect(errors, hasLength(1));
    });

    test('stopping twice, or before starting, is harmless', () async {
      await detector.stop();
      await detector.start();
      await detector.stop();
      await detector.stop();
      expect(mic.events.where((e) => e == 'released'), isNotEmpty);
    });

    test('dispose lets the microphone go and frees the engine', () async {
      await detector.start();
      await detector.dispose();
      expect(mic.events, contains('released'));
      expect(engine.disposes, 1);
    });
  });

  group('the microphone on the phone', () {
    const methods = MethodChannel('tempo/wake_mic');
    const audioChannel = EventChannel('tempo/wake_mic/audio');
    final calls = <MethodCall>[];

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methods, (call) async {
            calls.add(call);
            switch (call.method) {
              case 'prepare':
                return '/data/files/wake';
              case 'start':
                return {
                  'source': 'voice_communication',
                  'echoCancel': true,
                  'noiseSuppress': false,
                };
              default:
                return null;
            }
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methods, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(audioChannel, null);
    });

    test(
      'it asks the phone to unpack the model and takes the folder',
      () async {
        expect(await const ChannelWakeMic().prepareModel(), '/data/files/wake');
        expect(calls.single.method, 'prepare');
      },
    );

    test('start says which source the phone recorded from, and what '
        'cleaning it got', () async {
      final info = await const ChannelWakeMic().start();
      expect(info.source, 'voice_communication');
      expect(info.echoCancel, isTrue);
      expect(info.noiseSuppress, isFalse);
      expect(calls.single.method, 'start');
    });

    test('stop is a call that returns when the phone has let go', () async {
      await const ChannelWakeMic().stop();
      expect(calls.single.method, 'stop');
    });

    test('the audio arrives as bytes', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
            audioChannel,
            MockStreamHandler.inline(
              onListen: (arguments, sink) {
                sink.success(Uint8List.fromList([1, 2, 3, 4]));
                sink.endOfStream();
              },
            ),
          );
      final chunks = await const ChannelWakeMic().audio.toList();
      expect(chunks.single, [1, 2, 3, 4]);
    });
  });
}
