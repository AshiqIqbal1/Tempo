import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/api/media_urls.dart';
import 'package:tempo/src/audio/handler.dart';

import '../support/audio_platform.dart';
import '../support/fakes.dart';

/// Streams, covers and notification artwork all load with the session: the
/// bearer token rides on every media request the app makes.
const _bearer = {'Authorization': 'Bearer tok-alice'};

Future<void> settle() async {
  for (var i = 0; i < 100; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MediaUrls', () {
    final base = Uri.parse('http://tempo.test:8081');

    test('headers are the bearer token', () {
      expect(MediaUrls(base, token: 'tok-alice').headers, _bearer);
    });

    test('headers are empty without a token', () {
      expect(MediaUrls(base).headers, isEmpty);
      expect(MediaUrls(base, token: '').headers, isEmpty);
    });

    test('the token is never put in a URL', () {
      final urls = MediaUrls(base, token: 'tok-alice');
      for (final url in [urls.stream(1), urls.art(1), urls.thumbnail(1)]) {
        expect(url.toString(), isNot(contains('tok-alice')));
      }
    });
  });

  group('notification artwork', () {
    test('asks for the thumbnail with the session', () {
      final item = mediaItemFor(
        trackModel(5),
        MediaUrls(Uri.parse('http://tempo.test:8081'), token: 'tok-alice'),
      );
      expect(item.artUri.toString(), endsWith('/tracks/5/art/thumbnail'));
      expect(item.artHeaders, _bearer);
    });

    test('has no headers when nobody is signed in', () {
      final item = mediaItemFor(
        trackModel(5),
        MediaUrls(Uri.parse('http://tempo.test:8081')),
      );
      expect(item.artHeaders, isNull);
    });

    test('the queue entries carry no artwork and so no headers', () {
      final item = mediaItemFor(
        trackModel(5),
        MediaUrls(Uri.parse('http://tempo.test:8081'), token: 'tok-alice'),
        withArt: false,
      );
      expect(item.artUri, isNull);
      expect(item.artHeaders, isNull);
    });
  });

  group('with the native player', () {
    late FakeAudioPlatform platform;
    late TempoAudioHandler handler;
    final queue = [trackModel(1), trackModel(2), trackModel(3)];

    setUp(() {
      platform = FakeAudioPlatform.install();
      handler = TempoAudioHandler(eqStore: FakeEqStore());
      handler.setServer(Uri.parse('http://tempo.test:8081'));
    });

    test('every stream is requested with the session', () async {
      await handler.setSession('tok-alice');
      await handler.loadQueue(queue, 0);
      await settle();
      expect(platform.sourceHeaders, hasLength(3));
      for (final headers in platform.sourceHeaders) {
        expect(headers, _bearer);
      }
    });

    test('a track added to the queue is requested with the session', () async {
      await handler.setSession('tok-alice');
      await handler.loadQueue(queue.take(2).toList(), 0);
      await settle();
      await handler.appendToQueue([queue[2]]);
      await settle();
      expect(platform.sourceHeaders, hasLength(3));
      expect(platform.sourceHeaders.last, _bearer);
    });

    test('the lock screen item carries the session for its artwork', () async {
      await handler.setSession('tok-alice');
      await handler.loadQueue(queue, 1);
      await settle();
      expect(handler.mediaItem.value?.id, '2');
      expect(handler.mediaItem.value?.artHeaders, _bearer);
    });

    test('streams sent before sign in carry no session', () async {
      await handler.loadQueue(queue, 0);
      await settle();
      for (final headers in platform.sourceHeaders) {
        expect(headers, anyOf(isNull, isEmpty));
      }
    });

    test('a new token applies to the next queue', () async {
      await handler.setSession('tok-alice');
      await handler.setSession('tok-bob');
      await handler.loadQueue(queue, 0);
      await settle();
      expect(platform.sourceHeaders.first, {'Authorization': 'Bearer tok-bob'});
    });

    test('signing out stops playback and empties the queue', () async {
      await handler.setSession('tok-alice');
      await handler.loadQueue(queue, 0);
      await settle();
      expect(handler.hasQueue, isTrue);
      await handler.setSession(null);
      await settle();
      expect(handler.hasQueue, isFalse);
      expect(handler.mediaItem.value, isNull);
      expect(handler.player.playing, isFalse);
    });

    test('a new token keeps what is playing', () async {
      await handler.setSession('tok-alice');
      await handler.loadQueue(queue, 0);
      await settle();
      await handler.setSession('tok-alice-2');
      expect(handler.hasQueue, isTrue);
    });
  });
}
