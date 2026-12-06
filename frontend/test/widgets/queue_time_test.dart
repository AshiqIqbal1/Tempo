import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/widgets/queue_time.dart';

import '../support/screen_harness.dart';

void main() {
  group('queueMinutesLabel', () {
    test('adds the lengths up and rounds to whole minutes', () {
      final songs = [
        track(1, duration: 275),
        track(2, duration: 302),
        track(3, duration: 211),
        track(4, duration: 1200),
      ];
      // 1988 seconds is 33.1 minutes.
      expect(queueMinutesLabel(songs), '33 min');
    });

    test('rounds half a minute up', () {
      expect(queueMinutesLabel([track(1, duration: 90)]), '2 min');
      expect(queueMinutesLabel([track(1, duration: 89)]), '1 min');
    });

    test('a short queue never reads 0 min', () {
      expect(queueMinutesLabel([track(1, duration: 20)]), '1 min');
    });

    test('says nothing for an empty queue', () {
      expect(queueMinutesLabel(const []), isNull);
    });

    test('says nothing when any song has no length', () {
      final songs = [track(1, duration: 200), track(2, duration: 0)];
      expect(queueMinutesLabel(songs), isNull);
    });

    test('counts hours as minutes', () {
      expect(queueMinutesLabel([track(1, duration: 3 * 3600)]), '180 min');
    });
  });
}
