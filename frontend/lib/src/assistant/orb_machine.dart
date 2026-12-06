import 'package:flutter/foundation.dart';

/// What the orb is doing.
enum OrbPhase {
  /// Still and dim, the microphone closed.
  paused,
  listening,
  thinking,
  speaking,
}

/// Why the orb is paused.
enum PauseReason {
  none,

  /// The microphone is not allowed or not there.
  micOff,

  /// Another app took the audio (a call, a Bluetooth drop).
  audioTaken,

  /// A heard sentence waits for the person to confirm or fix it.
  confirm,

  /// A question about a call waits for a spoken answer ("Call Mum, mobile?").
  /// It looks like [confirm], but its answer is read as a call answer and a
  /// tap on the orb cancels the call.
  call,

  /// The turn failed.
  error,
}

enum OrbEvent {
  /// Voice mode opened with a microphone that works.
  opened,

  /// The microphone is not allowed.
  micDenied,

  /// A sentence was heard and is being sent.
  transcriptSent,

  /// A sentence was heard but the recognizer is unsure of it.
  needsConfirm,

  /// A call needs an answer and the question has been said: the orb waits for
  /// it. Only a turn that is running can be paused for it, never a listening
  /// orb, so silence still never pauses the orb.
  callAsked,

  /// The first sentence of the reply began to be spoken.
  speechStarted,

  /// The reply is over, spoken or not.
  replyFinished,

  /// The person tapped the orb.
  orbTapped,

  /// Another app took the audio.
  audioLost,

  /// The turn failed.
  failed,
}

@immutable
class OrbState {
  const OrbState(this.phase, {this.reason = PauseReason.none});

  final OrbPhase phase;
  final PauseReason reason;

  static const initial = OrbState(OrbPhase.paused);

  @override
  bool operator ==(Object other) =>
      other is OrbState && other.phase == phase && other.reason == reason;

  @override
  int get hashCode => Object.hash(phase, reason);

  @override
  String toString() => 'OrbState($phase, $reason)';
}

const _listening = OrbState(OrbPhase.listening);

/// The orb's next state. An event that makes no sense in the current state
/// (speech starting after the person talked over it, a reply ending while
/// paused) changes nothing, so a late arrival cannot reopen the microphone.
OrbState reduceOrb(OrbState s, OrbEvent e) {
  final paused = s.phase == OrbPhase.paused;
  final busy = s.phase == OrbPhase.thinking || s.phase == OrbPhase.speaking;
  switch (e) {
    case OrbEvent.opened:
      return paused ? _listening : s;
    case OrbEvent.micDenied:
      return const OrbState(OrbPhase.paused, reason: PauseReason.micOff);
    case OrbEvent.transcriptSent:
      final ready =
          s.phase == OrbPhase.listening ||
          (paused &&
              (s.reason == PauseReason.confirm ||
                  s.reason == PauseReason.call));
      return ready ? const OrbState(OrbPhase.thinking) : s;
    case OrbEvent.needsConfirm:
      return s.phase == OrbPhase.listening
          ? const OrbState(OrbPhase.paused, reason: PauseReason.confirm)
          : s;
    case OrbEvent.callAsked:
      return busy
          ? const OrbState(OrbPhase.paused, reason: PauseReason.call)
          : s;
    case OrbEvent.speechStarted:
      return s.phase == OrbPhase.thinking
          ? const OrbState(OrbPhase.speaking)
          : s;
    case OrbEvent.replyFinished:
      return busy ? _listening : s;
    case OrbEvent.orbTapped:
      if (paused) return s.reason == PauseReason.micOff ? s : _listening;
      return busy ? _listening : s;
    case OrbEvent.audioLost:
      if (paused && s.reason == PauseReason.micOff) return s;
      return const OrbState(OrbPhase.paused, reason: PauseReason.audioTaken);
    case OrbEvent.failed:
      return busy
          ? const OrbState(OrbPhase.paused, reason: PauseReason.error)
          : s;
  }
}
