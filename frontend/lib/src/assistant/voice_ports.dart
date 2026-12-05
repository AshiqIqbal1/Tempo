/// One piece of what the recognizer heard.
class SpeechHeard {
  const SpeechHeard(this.text, {this.isFinal = false, this.confidence = 0});

  final String text;

  /// The recognizer is done with this sentence. Until then [text] may change.
  final bool isFinal;

  /// 0 to 1. Zero or less means the recognizer did not say, which many phones
  /// do not.
  final double confidence;
}

/// How a listen ended.
enum SpeechEnd {
  /// It heard something and delivered it.
  finished,

  /// Nothing usable: silence, or speech it could not match.
  nothingHeard,

  /// The recognizer failed.
  failed,
}

/// Below this confidence a sentence is shown for the person to confirm. A
/// phone that gives no confidence is trusted.
const unsureConfidence = 0.6;

bool isUnsure(double confidence) =>
    confidence > 0 && confidence < unsureConfidence;

/// The phone's speech recognizer, heard one sentence at a time.
abstract class SpeechInput {
  /// Prepares the recognizer. False when it cannot be used (not allowed, or
  /// the phone has none).
  Future<bool> initialize();

  /// Starts listening for one sentence. [onHeard] gets live partial text and
  /// then a final result; [onEnd] says how the listen ended; [onLevel] gets
  /// the microphone level, 0 to 1, when the recognizer reports it.
  Future<void> listen({
    required void Function(SpeechHeard heard) onHeard,
    required void Function(SpeechEnd end) onEnd,
    void Function(double level)? onLevel,
  });

  /// Ends the listen and delivers what was heard so far.
  Future<void> stop();

  /// Abandons the listen.
  Future<void> cancel();
}

enum MicStatus { granted, denied, permanentlyDenied }

/// The microphone permission.
abstract class MicPermission {
  /// The permission as it is now, without asking.
  Future<MicStatus> status();

  /// Shows the system prompt. Does nothing when the person chose "don't ask
  /// again".
  Future<MicStatus> request();

  /// Opens the app's page in the phone's settings.
  Future<void> openSettings();
}

/// The audio session of voice mode: transient focus while it listens and
/// speaks, and word when another app takes the audio.
abstract class VoiceAudio {
  Future<void> begin();
  Future<void> end();

  /// Fires when another app takes the audio (a call, a Bluetooth drop).
  Stream<void> get lost;
}
