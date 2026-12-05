import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/device_voice.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

void main() {
  group('what the audio session reports', () {
    test('a permanent loss is lost for good', () {
      // Another app started playing. The audio session also gives the focus
      // up on this one, so nothing comes back by itself.
      expect(
        focusChangeFor(
          AudioInterruptionEvent(true, AudioInterruptionType.unknown),
        ),
        AudioFocusChange.lostForGood,
      );
    });

    test('a transient loss is lost for now', () {
      // A call or a prompt, and the phone's own recognizer while it listens.
      expect(
        focusChangeFor(
          AudioInterruptionEvent(true, AudioInterruptionType.pause),
        ),
        AudioFocusChange.lostForNow,
      );
    });

    test('a request to lower the volume is lost for now', () {
      expect(
        focusChangeFor(
          AudioInterruptionEvent(true, AudioInterruptionType.duck),
        ),
        AudioFocusChange.lostForNow,
      );
    });

    test('the end of an interruption is the focus back', () {
      for (final type in AudioInterruptionType.values) {
        expect(
          focusChangeFor(AudioInterruptionEvent(false, type)),
          AudioFocusChange.regained,
        );
      }
    });
  });
}
