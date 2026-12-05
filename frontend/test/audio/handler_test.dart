import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/api/media_urls.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/audio/stream_quality.dart';
import 'package:tempo/src/models/track.dart';
import 'package:just_audio/just_audio.dart';

import '../support/audio_platform.dart';
import '../support/fakes.dart';

/// Lets the player, the fake native plugin and the handler exchange events.
Future<void> settle() async {
  for (var i = 0; i < 100; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

final _urls = MediaUrls(Uri.parse('http://tempo.test:8081'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('nextToPlay', () {
    final a = QueueEntry(0, trackModel(1));
    final b = QueueEntry(1, trackModel(2));
    final c = QueueEntry(2, trackModel(3));

    test('repeat off is the first upcoming song, or nothing', () {
      expect(nextToPlay(LoopMode.off, a, [b, c], a), b);
      expect(nextToPlay(LoopMode.off, c, [], a), isNull);
    });
    test('repeat one is the current song', () {
      expect(nextToPlay(LoopMode.one, a, [b, c], a), a);
      expect(nextToPlay(LoopMode.one, c, [], a), c);
    });
    test('repeat all wraps to the start of the play order', () {
      expect(nextToPlay(LoopMode.all, a, [b, c], a), b);
      expect(nextToPlay(LoopMode.all, c, [], a), a);
      expect(nextToPlay(LoopMode.all, a, [], a), a);
    });
    test('nothing without a current song', () {
      for (final m in LoopMode.values) {
        expect(nextToPlay(m, null, [], null), isNull);
      }
    });
  });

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
      final item = mediaItemFor(
        trackModel(5, title: 'Jóga', artist: 'Björk'),
        MediaUrls(Uri.parse('http://tempo.test:8081')),
      );
      // Server routes: GET /tracks/{id}/art/thumbnail and GET /tracks/{id}/art.
      expect(item.artUri.toString(), endsWith('/tracks/5/art/thumbnail'));
      expect(item.extras?['artUrl'], endsWith('/tracks/5/art'));
      expect(item.title, 'Jóga');
      expect(item.id, '5');
    },
  );

  test('a track with an art hash uses the hash URLs for its art', () {
    final hash = 'ab12cd34' * 8;
    final item = mediaItemFor(
      TrackModel(
        id: 5,
        title: 'Jóga',
        artist: 'Björk',
        album: 'Homogénic',
        duration: 1,
        artHash: hash,
      ),
      MediaUrls(Uri.parse('http://tempo.test:8081')),
    );
    expect(
      item.artUri.toString(),
      'http://tempo.test:8081/api/v1/art/$hash?size=thumb',
    );
    expect(
      item.extras?['artUrl'],
      'http://tempo.test:8081/api/v1/art/$hash?size=full',
    );
    // The mini player draws its cover from the same thumbnail url.
    expect(item.extras?['thumbUrl'], item.artUri.toString());
  });

  group('with the native player', () {
    late FakeAudioPlatform platform;
    late TempoAudioHandler handler;
    late List<String> messages;
    final queue = [trackModel(1), trackModel(2), trackModel(3)];

    setUp(() {
      platform = FakeAudioPlatform.install();
      handler = TempoAudioHandler(eqStore: FakeEqStore());
      handler.setServer(Uri.parse('http://tempo.test:8081'));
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
      platform.failing.add(_urls.stream(queue[0].id).toString());
      await handler.loadQueue(queue, 0);
      await settle();
      expect(messages, hasLength(1));
      expect(messages.single, contains('Could not play "Track 1"'));
      expect(handler.player.currentIndex, 1);
      expect(handler.mediaItem.value?.id, '2');
      expect(handler.player.playing, isTrue);
    });

    final ten = [for (var id = 1; id <= 10; id++) trackModel(id)];

    for (final mode in [LoopMode.off, LoopMode.all]) {
      test('stops after 3 failed tracks in a row ($mode)', () async {
        await handler.player.setLoopMode(mode);
        platform.failing.addAll(ten.map((t) => _urls.stream(t.id).toString()));
        await handler.loadQueue(ten, 0);
        await settle();
        expect(messages, hasLength(3));
        expect(messages.last, contains('Could not play "Track 3"'));
        expect(handler.player.playing, isFalse);
      });
    }

    test('a track that plays resets the failure count', () async {
      platform.failing.addAll(
        [1, 2, 4, 5, 6, 7].map((id) => _urls.stream(ten[id - 1].id).toString()),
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
      platform.failing.add(_urls.stream(queue[0].id).toString());
      await handler.loadQueue(queue, 0);
      await settle();
      expect(messages, hasLength(1));
      expect(handler.player.playing, isFalse);
    });

    test('pressing play on a failed track tries it again', () async {
      final single = <TrackModel>[queue[0]];
      platform.failing.add(_urls.stream(single[0].id).toString());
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
        final replaced = handler.loadQueue([
          trackModel(4),
          trackModel(5),
          trackModel(6),
        ], 0);
        await settle();
        final chosen = handler.loadQueue([
          trackModel(7),
          trackModel(8),
          trackModel(9),
        ], 1);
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

  group('stream quality (C5)', () {
    late FakeAudioPlatform platform;
    late TempoAudioHandler handler;
    late List<String> messages;
    final queue = [trackModel(1), trackModel(2), trackModel(3)];

    /// The quality each source in the player's queue asks for.
    List<String?> sequenceQualities(TempoAudioHandler h) => [
      for (final s in h.player.sequence)
        (s as UriAudioSource).uri.queryParameters['quality'],
    ];

    setUp(() {
      platform = FakeAudioPlatform.install();
      handler = TempoAudioHandler(eqStore: FakeEqStore());
      handler.setServer(Uri.parse('http://tempo.test:8081'));
      messages = [];
      handler.playbackErrors.listen(messages.add);
    });

    test('a queue built at Medium asks for medium for every track', () async {
      handler.setStreamQuality(StreamQuality.medium);
      await handler.loadQueue(queue, 0);
      await settle();
      expect(platform.loadedUrls.single, [
        for (final t in queue)
          _urls.stream(t.id, quality: StreamQuality.medium).toString(),
      ]);
      expect(sequenceQualities(handler), everyElement('medium'));
    });

    test('with no choice made, a queue asks for Original', () async {
      await handler.loadQueue(queue, 0);
      await settle();
      expect(sequenceQualities(handler), everyElement('original'));
    });

    test('a queue built after a change uses the new quality', () async {
      handler.setStreamQuality(StreamQuality.medium);
      await handler.loadQueue(queue, 0);
      await settle();
      handler.setStreamQuality(StreamQuality.low);
      await handler.loadQueue([trackModel(4), trackModel(5)], 0);
      await settle();
      expect(sequenceQualities(handler), everyElement('low'));
    });

    test('tracks added to a queue use the quality in force', () async {
      handler.setStreamQuality(StreamQuality.high);
      await handler.loadQueue(queue, 0);
      await settle();
      await handler.appendToQueue([trackModel(4)]);
      await settle();
      expect(sequenceQualities(handler).last, 'high');
    });

    test(
      'switching network mid-track keeps the playing track and the queue',
      () async {
        handler.setStreamQuality(StreamQuality.medium);
        await handler.loadQueue(queue, 0);
        await settle();
        expect(handler.player.playing, isTrue);
        final loads = platform.loadedUrls.length;

        // Wi-Fi comes up while a track plays.
        handler.setStreamQuality(StreamQuality.original);
        await settle();

        expect(platform.loadedUrls.length, loads, reason: 'no reload');
        expect(handler.player.currentIndex, 0);
        expect(handler.player.playing, isTrue);
        expect(messages, isEmpty);
        expect(sequenceQualities(handler), everyElement('medium'));
        expect(handler.streamQuality, StreamQuality.original);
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
