import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/audio/handler.dart';
import 'package:frontend/src/models/track.dart';
import 'package:just_audio/just_audio.dart';

import '../support/audio_platform.dart';
import '../support/fakes.dart';

/// Lets the player, the fake native plugin and the handler exchange events.
Future<void> settle() async {
  for (var i = 0; i < 100; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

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

  test(
    'notification art is the thumbnail, the player keeps the full cover',
    () {
      final item = mediaItemFor(track(5, title: 'Jóga', artist: 'Björk'));
      // Server routes: GET /tracks/{id}/art/thumbnail and GET /tracks/{id}/art.
      expect(item.artUri.toString(), endsWith('/tracks/5/art/thumbnail'));
      expect(item.extras?['artUrl'], endsWith('/tracks/5/art'));
      expect(item.title, 'Jóga');
      expect(item.id, '5');
    },
  );

  group('with the native player', () {
    late FakeAudioPlatform platform;
    late TempoAudioHandler handler;
    late List<String> messages;
    final queue = [track(1), track(2), track(3)];

    setUp(() {
      platform = FakeAudioPlatform.install();
      handler = TempoAudioHandler(eqStore: FakeEqStore());
      messages = [];
      handler.playbackErrors.listen(messages.add);
    });

    test('loadQueue with an empty list does nothing', () async {
      final before = handler.mediaItem.value;
      await handler.loadQueue([], 0);
      expect(handler.hasQueue, isFalse);
      expect(handler.mediaItem.value, before);
    });

    test(
      'loadQueue clamps an out of range start index to the last track',
      () async {
        final loading = handler.loadQueue(queue, 5);
        expect(handler.mediaItem.value?.id, '3');
        await loading;
        await settle();
        expect(handler.player.currentIndex, 2);
        expect(handler.mediaItem.value?.id, '3');
        expect(messages, isEmpty);
      },
    );

    test('a track that cannot be opened is reported and skipped', () async {
      platform.failing.add(queue[0].streamUrl);
      await handler.loadQueue(queue, 0);
      await settle();
      expect(messages, hasLength(1));
      expect(messages.single, contains('Could not play "Track 1"'));
      expect(handler.player.currentIndex, 1);
      expect(handler.mediaItem.value?.id, '2');
      expect(handler.player.playing, isTrue);
    });

    final ten = [for (var id = 1; id <= 10; id++) track(id)];

    for (final mode in [LoopMode.off, LoopMode.all]) {
      test('stops after 3 failed tracks in a row ($mode)', () async {
        await handler.player.setLoopMode(mode);
        platform.failing.addAll(ten.map((t) => t.streamUrl));
        await handler.loadQueue(ten, 0);
        await settle();
        expect(messages, hasLength(3));
        expect(messages.last, contains('Could not play "Track 3"'));
        expect(handler.player.playing, isFalse);
      });
    }

    test('a track that plays resets the failure count', () async {
      platform.failing.addAll(
        [1, 2, 4, 5, 6, 7].map((id) => ten[id - 1].streamUrl),
      );
      await handler.loadQueue(ten, 0);
      await settle();
      expect(messages, hasLength(2));
      expect(handler.player.currentIndex, 2);
      expect(handler.player.processingState, ProcessingState.ready);

      unawaited(handler.skipToNext());
      await settle();
      expect(messages, hasLength(5));
      expect(messages.last, contains('Could not play "Track 6"'));
      expect(handler.player.playing, isFalse);
    });

    test('repeat one does not retry a failing track forever', () async {
      await handler.player.setLoopMode(LoopMode.one);
      platform.failing.add(queue[0].streamUrl);
      await handler.loadQueue(queue, 0);
      await settle();
      expect(messages, hasLength(1));
      expect(handler.player.playing, isFalse);
    });

    test('pressing play on a failed track tries it again', () async {
      final single = <TrackModel>[queue[0]];
      platform.failing.add(single[0].streamUrl);
      await handler.loadQueue(single, 0);
      await settle();
      expect(messages, hasLength(1));
      expect(handler.player.playing, isFalse);

      unawaited(handler.play());
      await settle();
      expect(messages, hasLength(2));

      platform.failing.clear();
      unawaited(handler.play());
      await settle();
      expect(messages, hasLength(2));
      expect(handler.player.processingState, ProcessingState.ready);
    });

    test(
      'a queue replaced mid-load plays the new choice without an error',
      () async {
        await handler.loadQueue(queue, 0);
        await settle();
        expect(handler.player.processingState, ProcessingState.ready);

        platform.loadGate = Completer<void>();
        final replaced = handler.loadQueue([track(4), track(5), track(6)], 0);
        await settle();
        final chosen = handler.loadQueue([track(7), track(8), track(9)], 1);
        await settle();
        platform.loadGate!.complete();
        await Future.wait([replaced, chosen]);
        await settle();

        expect(messages, isEmpty);
        expect(handler.player.currentIndex, 1);
        expect(handler.mediaItem.value?.id, '8');
        expect(handler.player.processingState, ProcessingState.ready);
      },
    );
  });

  group('errorActionFor', () {
    test('skips to the next track after one or two failures', () {
      expect(errorActionFor(failures: 1, hasNext: true), ErrorAction.skip);
      expect(errorActionFor(failures: 2, hasNext: true), ErrorAction.skip);
    });
    test('stops at the end of the queue', () {
      expect(errorActionFor(failures: 1, hasNext: false), ErrorAction.stop);
    });
    test('stops after 3 failures in a row', () {
      expect(errorActionFor(failures: 3, hasNext: true), ErrorAction.stop);
    });
  });
}
