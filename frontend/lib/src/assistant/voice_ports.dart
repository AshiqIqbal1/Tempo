/// One piece of what the recognizer heard.
class SpeechHeard {
  const SpeechHeard(
    this.text, {
    this.isFinal = false,
    this.confidence = 0,
    this.segments = const [],
  });

  /// Everything said in this listen so far, not only the latest phrase. A
  /// recognizer that starts again after a pause is joined up by the port's
  /// implementation, so the text only grows or is revised.
  final String text;

  /// The recognizer is done with this sentence. Until then [text] may change.
  final bool isFinal;

  /// 0 to 1. Zero or less means the recognizer did not say, which many phones
  /// do not.
  final double confidence;

  /// The pieces [text] was joined from, when the recognizer sent it in more
  /// than one: its words started again after a pause, or it changed its mind
  /// about the first word ("cool", then "call mum" is "cool call mum").
  /// Empty when the port does not keep them, and then [text] is one piece.
  final List<String> segments;
}

/// How a listen ended.
enum SpeechEnd {
  /// It heard something and delivered it, as a final [SpeechHeard] just before.
  /// A recognizer that gave up after words (no match, a timeout) still ends
  /// this way, with the words it had.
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
  /// the microphone level, 0 to 1, when the recognizer reports it. A final
  /// [SpeechHeard] is followed by exactly one [onEnd]; nothing is delivered
  /// after [cancel].
  ///
  /// A phone's recognizer calls a quiet of about a second the end of the turn,
  /// which cuts a sentence off at a pause between its words. With a
  /// [pauseTolerance] the listen ends only after the person has been quiet for
  /// that long since the last word: a recognizer that ends its turn sooner is
  /// asked to listen again, and what comes after is joined to what came
  /// before. It also waits longer for the person to start. [actNow] says that
  /// words are a whole command that needs no more, such as "next": they end
  /// the listen as soon as the recognizer delivers them, with no wait. The
  /// default, no tolerance, ends the listen when the recognizer does.
  Future<void> listen({
    required void Function(SpeechHeard heard) onHeard,
    required void Function(SpeechEnd end) onEnd,
    void Function(double level)? onLevel,
    Duration pauseTolerance = Duration.zero,
    bool Function(String words)? actNow,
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

/// What the audio session says about the focus voice mode holds.
enum AudioFocusChange {
  /// Someone took the focus and did not say they will give it back, such as
  /// another app that started playing.
  lostForGood,

  /// Someone took the focus for a while and will give it back: a call, a
  /// prompt, or the phone's own recognizer while it listens.
  lostForNow,

  /// The focus is back.
  regained,
}

/// The audio session of voice mode: transient focus while it listens and
/// speaks, and word when the focus is taken or comes back. The session cannot
/// say who took it; the voice controller works that out.
abstract class VoiceAudio {
  Future<void> begin();
  Future<void> end();

  /// The focus voice mode holds, taken and given back.
  Stream<AudioFocusChange> get focus;
}
