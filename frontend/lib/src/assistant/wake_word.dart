import 'package:flutter/services.dart';

/// The wake word, "hey Tempo", heard on the phone and nowhere else.
///
/// A detector listens to the microphone for the phrase and says when it hears
/// it. It never stores or sends audio. It and the phone's speech recognizer
/// share one microphone and must never hold it together: [start] takes it and
/// [stop] gives it back, and the voice controller waits for [stop] to finish
/// before the recognizer listens.
abstract class WakeWordDetector {
  /// False where there is no detector (anything but Android). Voice mode then
  /// listens hands free, as it did before there was a wake word.
  bool get supported;

  /// Prepares the model. False when it cannot be used. Does not touch the
  /// microphone.
  Future<bool> load();

  /// Takes the microphone and starts listening for the phrase. Completes when
  /// the microphone is held. Throws when it cannot be taken.
  Future<void> start();

  /// Gives the microphone back. Completes when it is let go, so that the
  /// recognizer can have it. Safe to call when it is not held.
  Future<void> stop();

  /// One event each time the phrase is heard. An error event says the detector
  /// has broken and will hear nothing more.
  Stream<void> get detections;

  /// Lets go of the microphone and the model for good.
  Future<void> dispose();
}

/// A phone with no detector: voice mode listens hands free.
class UnsupportedWakeWord implements WakeWordDetector {
  const UnsupportedWakeWord();

  @override
  bool get supported => false;

  @override
  Future<bool> load() async => false;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Stream<void> get detections => const Stream.empty();

  @override
  Future<void> dispose() async {}
}

/// What tells the person the phrase was heard, as the orb wakes.
abstract class WakeCue {
  Future<void> play();
}

/// A short, soft tick under the finger, with no sound: the music is playing
/// and the microphone is open, so a sound would only be heard by both.
class HapticWakeCue implements WakeCue {
  const HapticWakeCue();

  @override
  Future<void> play() async {
    try {
      await HapticFeedback.selectionClick();
    } on Object {
      // A phone without a vibration motor has no cue; the orb still wakes.
    }
  }
}
