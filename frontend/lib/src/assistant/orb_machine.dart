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

  /// Eight seconds of silence, or nothing understood twice.
  silence,

  /// The microphone is not allowed or not there.
  micOff,

  /// Another app took the audio (a call, a Bluetooth drop).
  audioTaken,

  /// A heard sentence waits for the person to confirm or fix it.
  confirm,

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

  /// The recognizer ended with nothing it could use.
  nothingUnderstood,

  /// Nobody spoke for the silence time.
  silenceTimeout,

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
  const OrbState(this.phase, {this.reason = PauseReason.none, this.empty = 0});

  final OrbPhase phase;
  final PauseReason reason;

  /// How many listens in a row ended with nothing understood.
  final int empty;

  static const initial = OrbState(OrbPhase.paused);

  /// One retry of nothing understood, then the orb pauses.
  static const maxEmptyListens = 1;

  @override
  bool operator ==(Object other) =>
      other is OrbState &&
      other.phase == phase &&
      other.reason == reason &&
      other.empty == empty;

  @override
  int get hashCode => Object.hash(phase, reason, empty);

  @override
  String toString() => 'OrbState($phase, $reason, empty: $empty)';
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
          (paused && s.reason == PauseReason.confirm);
      return ready ? const OrbState(OrbPhase.thinking) : s;
    case OrbEvent.needsConfirm:
      return s.phase == OrbPhase.listening
          ? const OrbState(OrbPhase.paused, reason: PauseReason.confirm)
          : s;
    case OrbEvent.nothingUnderstood:
      if (s.phase != OrbPhase.listening) return s;
      return s.empty < OrbState.maxEmptyListens
          ? OrbState(OrbPhase.listening, empty: s.empty + 1)
          : const OrbState(OrbPhase.paused, reason: PauseReason.silence);
    case OrbEvent.silenceTimeout:
      return s.phase == OrbPhase.listening
          ? const OrbState(OrbPhase.paused, reason: PauseReason.silence)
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
