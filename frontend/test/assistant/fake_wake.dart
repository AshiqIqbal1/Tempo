import 'dart:async';

import 'package:tempo/src/assistant/wake_word.dart';

/// Who holds the microphone, in order. The wake word detector and the phone's
/// recognizer share it, and must never hold it together.
class MicLog {
  final List<String> events = [];

  bool wakeHolds = false;
  bool inputHolds = false;

  /// How many times one of them took the microphone while the other had it.
  int overlaps = 0;

  void wakeStart() {
    events.add('wake.start');
    if (inputHolds) overlaps++;
    wakeHolds = true;
  }

  void wakeStop() {
    events.add('wake.stop');
    wakeHolds = false;
  }

  void inputStart() {
    events.add('input.listen');
    if (wakeHolds) overlaps++;
    inputHolds = true;
  }

  void inputEnd() {
    if (!inputHolds) return;
    events.add('input.end');
    inputHolds = false;
  }
}

/// A detector the test says "hey Tempo" to. It only hears while it has the
/// microphone, as the real one does.
class FakeWakeWord implements WakeWordDetector {
  FakeWakeWord({MicLog? mic}) : mic = mic ?? MicLog();

  final MicLog mic;

  @override
  bool supported = true;

  /// False makes [load] report that the model could not be loaded.
  bool canLoad = true;

  /// True makes [load] throw.
  bool loadThrows = false;

  /// True makes [start] fail, as a microphone that is busy would.
  bool startFails = false;

  /// When set, [stop] waits for it, as a microphone that is slow to let go.
  Completer<void>? stopGate;

  int loads = 0;
  int starts = 0;
  int stops = 0;
  int disposes = 0;

  final _hits = StreamController<void>.broadcast();

  bool get armed => mic.wakeHolds;

  @override
  Stream<void> get detections => _hits.stream;

  @override
  Future<bool> load() async {
    loads++;
    if (loadThrows) throw StateError('no model');
    return canLoad;
  }

  @override
  Future<void> start() async {
    starts++;
    if (startFails) throw StateError('microphone busy');
    mic.wakeStart();
  }

  @override
  Future<void> stop() async {
    stops++;
    final gate = stopGate;
    if (gate != null) await gate.future;
    if (mic.wakeHolds) mic.wakeStop();
  }

  @override
  Future<void> dispose() async {
    disposes++;
    if (mic.wakeHolds) mic.wakeStop();
  }

  /// The person says "hey Tempo". Nothing is heard unless the detector has the
  /// microphone.
  void hear() {
    if (mic.wakeHolds) _hits.add(null);
  }

  /// The detector breaks while it listens.
  void breakDown() => _hits.addError(StateError('the microphone died'));
}

/// The short sound or buzz that says "I heard you".
class FakeWakeCue implements WakeCue {
  int plays = 0;

  @override
  Future<void> play() async => plays++;
}
