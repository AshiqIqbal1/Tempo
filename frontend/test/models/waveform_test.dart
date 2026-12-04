import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/models/waveform.dart';

Map<String, Object?> _ready([List<int>? peaks]) => {
  'status': 'ready',
  'peaks': peaks ?? List.generate(120, (i) => i * 2),
};

void main() {
  group('Waveform.parse', () {
    test('a ready answer carries its 120 peaks', () {
      final w = Waveform.parse(_ready());
      expect(w.status, WaveformStatus.ready);
      expect(w.peaks, hasLength(120));
      expect(w.peaks!.first, 0);
      expect(w.peaks![5], 10);
    });

    test('a pending answer has no peaks and asks to try again', () {
      final w = Waveform.parse({'status': 'pending', 'peaks': null});
      expect(w.status, WaveformStatus.pending);
      expect(w.peaks, isNull);
    });

    test('a failed analysis shows the plain seek bar, not a waveform', () {
      final w = Waveform.parse({'status': 'failed', 'peaks': null});
      expect(w.status, WaveformStatus.unavailable);
      expect(w.peaks, isNull);
    });

    test('ffmpeg missing on the server is unavailable', () {
      final w = Waveform.parse({'status': 'unavailable', 'peaks': null});
      expect(w.status, WaveformStatus.unavailable);
      expect(w.peaks, isNull);
    });

    test('an unknown status is unavailable, never a crash', () {
      final w = Waveform.parse({'status': 'something new', 'peaks': null});
      expect(w.status, WaveformStatus.unavailable);
    });

    test('a ready answer with the wrong number of peaks is unavailable', () {
      final w = Waveform.parse(_ready(List.filled(119, 5)));
      expect(w.status, WaveformStatus.unavailable);
      expect(w.peaks, isNull);
    });

    test('a peak outside 0..255 makes the answer unusable', () {
      final peaks = List.filled(120, 5)..[7] = 256;
      final w = Waveform.parse(_ready(peaks));
      expect(w.status, WaveformStatus.unavailable);
    });

    test('a peak that is not a whole number makes the answer unusable', () {
      final peaks = List<Object?>.filled(120, 5)..[3] = 'loud';
      final w = Waveform.parse({'status': 'ready', 'peaks': peaks});
      expect(w.status, WaveformStatus.unavailable);
    });

    test('a body that is not an object is unavailable', () {
      expect(Waveform.parse(null).status, WaveformStatus.unavailable);
      expect(Waveform.parse([1, 2, 3]).status, WaveformStatus.unavailable);
    });
  });
}
