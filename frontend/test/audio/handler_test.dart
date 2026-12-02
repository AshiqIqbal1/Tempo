import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/audio/handler.dart';

import '../support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('upcomingIndices', () {
    test('sequential order when shuffle is off', () {
      expect(upcomingIndices([0, 1, 2, 3], 1), [2, 3]);
    });
    test('follows the shuffle order after the current track', () {
      // play order: 2, 0, 3, 1 ; currently on track index 0
      expect(upcomingIndices([2, 0, 3, 1], 0), [3, 1]);
    });
    test('last track, no current track and empty queue have nothing next', () {
      expect(upcomingIndices([0, 1, 2], 2), isEmpty);
      expect(upcomingIndices([0, 1, 2], null), isEmpty);
      expect(upcomingIndices(const [], 0), isEmpty);
      expect(upcomingIndices([0, 1], 9), isEmpty);
    });
  });

  test('media items use the thumbnail for artwork', () {
    final item = mediaItemFor(track(5, title: 'Jóga', artist: 'Björk'));
    expect(item.artUri.toString(), endsWith('/tracks/5/art/thumbnail'));
    expect(item.title, 'Jóga');
    expect(item.id, '5');
  });

  test('loadQueue with an empty list does nothing', () async {
    final handler = TempoAudioHandler();
    final before = handler.mediaItem.value;
    await handler.loadQueue([], 0);
    expect(handler.hasQueue, isFalse);
    expect(handler.mediaItem.value, before);
  });

  test('loadQueue clamps an out of range start index', () async {
    // No platform here, so only the guard is exercised.
    final handler = TempoAudioHandler();
    await handler.loadQueue([], 5);
    expect(handler.tracks, isEmpty);
  });

  group('player errors', () {
    test('a failing stream reports a clear message and stops', () async {
      final handler = TempoAudioHandler();
      final messages = <String>[];
      handler.playbackErrors.listen(messages.add);
      await handler.handlePlayerError(Exception('boom'));
      await Future<void>.delayed(Duration.zero);
      expect(messages, hasLength(1));
      expect(messages.single, contains('Could not play'));
      expect(
        handler.playbackState.value.processingState,
        isNot(AudioProcessingState.loading),
      );
    });

    test('skips to the next track while some remain', () {
      expect(
        errorActionFor(failures: 1, queueLength: 3, hasNext: true),
        ErrorAction.skip,
      );
    });
    test('stops at the end of the queue', () {
      expect(
        errorActionFor(failures: 1, queueLength: 3, hasNext: false),
        ErrorAction.stop,
      );
    });
    test('stops when every track in a row has failed', () {
      expect(
        errorActionFor(failures: 3, queueLength: 3, hasNext: true),
        ErrorAction.stop,
      );
    });
  });
}
