import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/orb_machine.dart';

OrbState _run(Iterable<OrbEvent> events, [OrbState start = OrbState.initial]) =>
    events.fold(start, reduceOrb);

void main() {
  group('the four states', () {
    test('voice mode opens paused until it is opened', () {
      expect(OrbState.initial.phase, OrbPhase.paused);
    });

    test('opening listens at once', () {
      final s = reduceOrb(OrbState.initial, OrbEvent.opened);
      expect(s.phase, OrbPhase.listening);
    });

    test('a heard sentence sends and the orb thinks', () {
      final s = _run([OrbEvent.opened, OrbEvent.transcriptSent]);
      expect(s.phase, OrbPhase.thinking);
    });

    test('the first spoken sentence moves thinking to speaking', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.transcriptSent,
        OrbEvent.speechStarted,
      ]);
      expect(s.phase, OrbPhase.speaking);
    });

    test('after the reply the mic opens again, hands free', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.transcriptSent,
        OrbEvent.speechStarted,
        OrbEvent.replyFinished,
      ]);
      expect(s.phase, OrbPhase.listening);
    });

    test('a reply with nothing to speak goes from thinking to listening', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.transcriptSent,
        OrbEvent.replyFinished,
      ]);
      expect(s.phase, OrbPhase.listening);
    });
  });

  group('silence', () {
    test('eight seconds of silence pauses the orb', () {
      final s = _run([OrbEvent.opened, OrbEvent.silenceTimeout]);
      expect(s.phase, OrbPhase.paused);
      expect(s.reason, PauseReason.silence);
    });

    test('nothing understood is retried once, then the orb pauses', () {
      var s = _run([OrbEvent.opened, OrbEvent.nothingUnderstood]);
      expect(s.phase, OrbPhase.listening, reason: 'one retry');
      s = reduceOrb(s, OrbEvent.nothingUnderstood);
      expect(s.phase, OrbPhase.paused);
      expect(s.reason, PauseReason.silence);
    });

    test('being understood gives the retry back', () {
      var s = _run([OrbEvent.opened, OrbEvent.nothingUnderstood]);
      s = _run([
        OrbEvent.transcriptSent,
        OrbEvent.replyFinished,
        OrbEvent.nothingUnderstood,
      ], s);
      expect(s.phase, OrbPhase.listening);
    });
  });

  group('tapping the orb', () {
    test('wakes it from paused', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.silenceTimeout,
        OrbEvent.orbTapped,
      ]);
      expect(s.phase, OrbPhase.listening);
      expect(s.reason, PauseReason.none);
    });

    test('talks over the voice (barge-in)', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.transcriptSent,
        OrbEvent.speechStarted,
        OrbEvent.orbTapped,
      ]);
      expect(s.phase, OrbPhase.listening);
    });

    test('stops the thinking and listens', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.transcriptSent,
        OrbEvent.orbTapped,
      ]);
      expect(s.phase, OrbPhase.listening);
    });

    test('while listening it changes nothing', () {
      final s = _run([OrbEvent.opened, OrbEvent.orbTapped]);
      expect(s.phase, OrbPhase.listening);
    });

    test('does not wake an orb whose microphone is off', () {
      final s = _run([OrbEvent.micDenied, OrbEvent.orbTapped]);
      expect(s.phase, OrbPhase.paused);
      expect(s.reason, PauseReason.micOff);
    });
  });

  group('when the mic is off', () {
    test('a denied microphone leaves the orb paused with that reason', () {
      final s = reduceOrb(OrbState.initial, OrbEvent.micDenied);
      expect(s.phase, OrbPhase.paused);
      expect(s.reason, PauseReason.micOff);
    });

    test('opening after the microphone came back listens', () {
      final s = _run([OrbEvent.micDenied, OrbEvent.opened]);
      expect(s.phase, OrbPhase.listening);
      expect(s.reason, PauseReason.none);
    });
  });

  group('an unsure transcript', () {
    test('waits to be confirmed, paused', () {
      final s = _run([OrbEvent.opened, OrbEvent.needsConfirm]);
      expect(s.phase, OrbPhase.paused);
      expect(s.reason, PauseReason.confirm);
    });

    test('confirming sends it', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.needsConfirm,
        OrbEvent.transcriptSent,
      ]);
      expect(s.phase, OrbPhase.thinking);
    });

    test('tapping the orb throws it away and listens', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.needsConfirm,
        OrbEvent.orbTapped,
      ]);
      expect(s.phase, OrbPhase.listening);
    });
  });

  group('interruptions', () {
    test('another app taking the audio pauses the orb, from any state', () {
      for (final path in <List<OrbEvent>>[
        [OrbEvent.opened],
        [OrbEvent.opened, OrbEvent.transcriptSent],
        [OrbEvent.opened, OrbEvent.transcriptSent, OrbEvent.speechStarted],
      ]) {
        final s = _run([...path, OrbEvent.audioLost]);
        expect(s.phase, OrbPhase.paused, reason: '$path');
        expect(s.reason, PauseReason.audioTaken);
      }
    });

    test('the mic never reopens by itself after that', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.audioLost,
        OrbEvent.replyFinished,
        OrbEvent.speechStarted,
        OrbEvent.nothingUnderstood,
      ]);
      expect(s.phase, OrbPhase.paused);
      expect(s.reason, PauseReason.audioTaken);
    });

    test('a turn that fails pauses the orb', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.transcriptSent,
        OrbEvent.failed,
      ]);
      expect(s.phase, OrbPhase.paused);
      expect(s.reason, PauseReason.error);
    });
  });

  group('events that arrive late are ignored', () {
    test('speech starting after a barge-in', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.transcriptSent,
        OrbEvent.speechStarted,
        OrbEvent.orbTapped,
        OrbEvent.speechStarted,
      ]);
      expect(s.phase, OrbPhase.listening);
    });

    test('a reply finishing while paused does not wake the mic', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.silenceTimeout,
        OrbEvent.replyFinished,
      ]);
      expect(s.phase, OrbPhase.paused);
    });

    test('a failure after the person already moved on', () {
      final s = _run([
        OrbEvent.opened,
        OrbEvent.transcriptSent,
        OrbEvent.orbTapped,
        OrbEvent.failed,
      ]);
      expect(s.phase, OrbPhase.listening);
    });
  });
}
