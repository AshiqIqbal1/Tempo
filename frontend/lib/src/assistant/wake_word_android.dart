import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;
import 'package:tempo/src/assistant/wake_word.dart';

/// How the phone recorded for the detector: the source it asked Android for
/// ("voice_communication" is the video call microphone, "mic" the plain one it
/// falls back to) and which of Android's cleaning stages it could turn on.
class WakeMicInfo {
  const WakeMicInfo({
    required this.source,
    this.echoCancel = false,
    this.noiseSuppress = false,
  });

  final String source;
  final bool echoCancel;
  final bool noiseSuppress;

  @override
  String toString() =>
      'WakeMicInfo($source, echoCancel: $echoCancel, '
      'noiseSuppress: $noiseSuppress)';
}

/// The microphone side of the detector, in Android's own code: it records
/// 16 kHz mono 16-bit audio and hands it over in 100 ms pieces.
abstract class WakeMic {
  /// Unpacks the model files from the app into a folder and says where.
  Future<String> prepareModel();

  /// Takes the microphone. Records from the video call source with echo
  /// cancelling and noise suppression on when the phone has them, and from
  /// the plain microphone when it does not.
  Future<WakeMicInfo> start();

  /// The audio, while the microphone is held.
  Stream<Uint8List> get audio;

  /// Lets the microphone go. Completes when Android has it back.
  Future<void> stop();
}

/// The Android implementation of [WakeMic], over a method channel and an
/// event channel (see `WakeMicChannel.kt`).
class ChannelWakeMic implements WakeMic {
  const ChannelWakeMic();

  static const _methods = MethodChannel('tempo/wake_mic');
  static const _audio = EventChannel('tempo/wake_mic/audio');

  @override
  Future<String> prepareModel() async {
    final dir = await _methods.invokeMethod<String>('prepare');
    if (dir == null || dir.isEmpty) {
      throw StateError('The wake word model could not be unpacked');
    }
    return dir;
  }

  @override
  Future<WakeMicInfo> start() async {
    final info = await _methods.invokeMapMethod<String, Object?>('start');
    return WakeMicInfo(
      source: (info?['source'] as String?) ?? 'mic',
      echoCancel: info?['echoCancel'] == true,
      noiseSuppress: info?['noiseSuppress'] == true,
    );
  }

  @override
  Stream<Uint8List> get audio =>
      _audio.receiveBroadcastStream().map((event) => event as Uint8List);

  @override
  Future<void> stop() => _methods.invokeMethod<void>('stop');
}

/// What turns audio into "the phrase was said".
abstract class WakeEngine {
  /// Loads the model from [modelDir]. Throws when it cannot.
  Future<void> load(String modelDir);

  /// Gives the engine 16-bit little-endian PCM at 16 kHz.
  void feed(Uint8List pcm16);

  /// One event for each time the phrase is heard.
  Stream<void> get hits;

  /// Forgets the audio so far, so a new wait starts from silence.
  void reset();

  Future<void> dispose();
}

/// The wake word detector of the app: Android records, a small keyword
/// spotting model decides, and nothing leaves the phone.
class SherpaWakeWord implements WakeWordDetector {
  SherpaWakeWord({WakeMic? mic, WakeEngine? engine})
    : _mic = mic ?? const ChannelWakeMic(),
      _engine = engine ?? SherpaEngine();

  final WakeMic _mic;
  final WakeEngine _engine;
  final _detections = StreamController<void>.broadcast();
  StreamSubscription<Uint8List>? _audio;
  StreamSubscription<void>? _hits;
  bool _listening = false;
  bool _loaded = false;

  @override
  bool get supported => true;

  @override
  Stream<void> get detections => _detections.stream;

  @override
  Future<bool> load() async {
    if (_loaded) return true;
    try {
      final dir = await _mic.prepareModel();
      await _engine.load(dir);
      _hits ??= _engine.hits.listen((_) {
        // A hit that was on its way when the microphone was let go is stale.
        if (_listening) _detections.add(null);
      });
      _loaded = true;
      return true;
    } on Object {
      return false;
    }
  }

  @override
  Future<void> start() async {
    if (_listening) return;
    _engine.reset();
    final stream = _mic.audio;
    final subscription = stream.listen(
      _engine.feed,
      onError: (Object error, StackTrace stack) {
        if (_listening) _detections.addError(error, stack);
      },
    );
    try {
      await _mic.start();
    } on Object {
      await subscription.cancel();
      rethrow;
    }
    _audio = subscription;
    _listening = true;
  }

  @override
  Future<void> stop() async {
    _listening = false;
    final audio = _audio;
    _audio = null;
    await audio?.cancel();
    await _mic.stop();
    _engine.reset();
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _hits?.cancel();
    _hits = null;
    _loaded = false;
    await _engine.dispose();
  }
}

/// The keyword spotting model (sherpa-onnx), run in an isolate of its own so
/// that listening never takes a frame from the screen.
class SherpaEngine implements WakeEngine {
  Isolate? _isolate;
  SendPort? _commands;
  ReceivePort? _replies;
  final _hits = StreamController<void>.broadcast();

  @override
  Stream<void> get hits => _hits.stream;

  @override
  Future<void> load(String modelDir) async {
    if (_isolate != null) return;
    final replies = ReceivePort();
    final ready = Completer<SendPort>();
    replies.listen((message) {
      if (message is SendPort) {
        ready.complete(message);
      } else if (message is String && message.startsWith('error:')) {
        if (!ready.isCompleted) {
          ready.completeError(StateError(message.substring(6)));
        }
      } else if (message == 'hit') {
        _hits.add(null);
      }
    });
    _replies = replies;
    try {
      _isolate = await Isolate.spawn(_run, [replies.sendPort, modelDir]);
      _commands = await ready.future.timeout(const Duration(seconds: 20));
    } on Object {
      await dispose();
      rethrow;
    }
  }

  @override
  void feed(Uint8List pcm16) {
    _commands?.send(TransferableTypedData.fromList([pcm16]));
  }

  @override
  void reset() => _commands?.send('reset');

  @override
  Future<void> dispose() async {
    _commands?.send('dispose');
    _commands = null;
    _isolate?.kill();
    _isolate = null;
    _replies?.close();
    _replies = null;
  }

  /// The isolate: the spotter and one stream, fed with what [feed] sends.
  static void _run(List<Object> args) {
    final out = args[0] as SendPort;
    final dir = args[1] as String;
    final inbox = ReceivePort();
    sherpa.KeywordSpotter? spotter;
    sherpa.OnlineStream? stream;
    try {
      sherpa.initBindings();
      spotter = sherpa.KeywordSpotter(
        sherpa.KeywordSpotterConfig(
          model: sherpa.OnlineModelConfig(
            transducer: sherpa.OnlineTransducerModelConfig(
              encoder: '$dir/encoder.int8.onnx',
              decoder: '$dir/decoder.int8.onnx',
              joiner: '$dir/joiner.int8.onnx',
            ),
            tokens: '$dir/tokens.txt',
            // One thread: a wake word is a background job, and a second core
            // would only cost the battery more.
            numThreads: 1,
          ),
          keywordsFile: '$dir/keywords.txt',
        ),
      );
      stream = spotter.createStream();
    } on Object catch (error) {
      out.send('error:$error');
      return;
    }
    out.send(inbox.sendPort);
    inbox.listen((message) {
      final s = spotter!;
      if (message is TransferableTypedData) {
        final bytes = message.materialize().asUint8List();
        final samples = _toFloats(bytes);
        stream!.acceptWaveform(samples: samples, sampleRate: 16000);
        while (s.isReady(stream)) {
          s.decode(stream);
          if (s.getResult(stream).keyword.isNotEmpty) {
            out.send('hit');
            s.reset(stream);
          }
        }
      } else if (message == 'reset') {
        s.reset(stream!);
      } else if (message == 'dispose') {
        stream?.free();
        s.free();
        inbox.close();
      }
    });
  }

  /// 16-bit little-endian PCM as floats between -1 and 1.
  static Float32List _toFloats(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final count = bytes.lengthInBytes ~/ 2;
    final out = Float32List(count);
    for (var i = 0; i < count; i++) {
      out[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }
}
