import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/audio/handler.dart';

import '../support/audio_platform.dart';
import '../support/fakes.dart';

Future<void> settle() async {
  for (var i = 0; i < 100; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Always answers the same number, so the song a shuffle starts on is known.
class _Fixed implements Random {
  _Fixed(this.value);
  final int value;

  @override
  int nextInt(int max) => value % max;

  @override
  bool nextBool() => false;

  @override
  double nextDouble() => 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TempoAudioHandler handler;
  final four = [for (var id = 1; id <= 4; id++) trackModel(id)];

  setUp(() {
    FakeAudioPlatform.install();
    handler = TempoAudioHandler(eqStore: FakeEqStore());
    handler.setServer(Uri.parse('http://tempo.test:8081'));
  });

  group('loadShuffled', () {
    test('queues the whole list and turns shuffle on', () async {
      await handler.loadShuffled(four);
      await settle();
      expect(handler.tracks.map((t) => t.id), [1, 2, 3, 4]);
      expect(handler.shuffleEnabled, isTrue);
    });

    test('starts on a random song, not always the first', () async {
      await handler.loadShuffled(four, _Fixed(2));
      await settle();
      expect(handler.currentTrack?.id, 3);
      expect(handler.shuffleEnabled, isTrue);
    });

    test(
      'the song it starts on is first, and every song follows once',
      () async {
        for (var round = 0; round < 20; round++) {
          await handler.loadShuffled(four, Random(round));
          await settle();
          final first = handler.currentTrack!.id;
          final order = [
            first,
            for (final e in handler.upcomingEntries) e.track.id,
          ];
          expect(order.toSet(), {1, 2, 3, 4}, reason: 'round $round');
          expect(order, hasLength(4), reason: 'round $round');
        }
      },
    );

    test(
      'with no tracks it does nothing and leaves shuffle as it was',
      () async {
        await handler.loadShuffled(const []);
        await settle();
        expect(handler.hasQueue, isFalse);
        expect(handler.shuffleEnabled, isFalse);
      },
    );

    test('one song plays that song', () async {
      await handler.loadShuffled([trackModel(7)]);
      await settle();
      expect(handler.currentTrack?.id, 7);
      expect(handler.upcomingEntries, isEmpty);
    });
  });
}
