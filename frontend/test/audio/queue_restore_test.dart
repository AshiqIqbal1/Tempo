import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/api/media_urls.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/audio/queue_keeper.dart';
import 'package:tempo/src/audio/queue_store.dart';

import '../support/audio_platform.dart';
import '../support/fakes.dart';

const _alice = 'http://tempo.test:8081|alice';
const _bob = 'http://tempo.test:8081|bob';

Future<void> settle() async {
  for (var i = 0; i < 100; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SavedQueue saved(List<int> ids, {int index = 0, Duration? position}) =>
      SavedQueue(
        tracks: [for (final id in ids) trackModel(id)],
        index: index,
        position: position ?? Duration.zero,
      );

  group('the saved queue', () {
    test('survives a restart of the store, with the track details', () async {
      SharedPreferences.setMockInitialValues({});
      var prefs = await SharedPreferences.getInstance();
      await PrefsQueueStore(prefs).write(
        _alice,
        SavedQueue(
          tracks: [
            trackModel(4, title: 'Four', artist: 'Ann', album: 'Alb'),
            trackModel(8),
          ],
          index: 1,
          position: const Duration(seconds: 42),
        ),
      );
      prefs = await SharedPreferences.getInstance();
      final back = PrefsQueueStore(prefs).read(_alice)!;
      expect(back.ids, [4, 8]);
      expect(back.tracks.first.title, 'Four');
      expect(back.tracks.first.artist, 'Ann');
      expect(back.tracks.first.album, 'Alb');
      expect(back.tracks.first.duration, 180);
      expect(back.index, 1);
      expect(back.position, const Duration(seconds: 42));
    });

    test('is not handed to another user or server', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PrefsQueueStore(await SharedPreferences.getInstance());
      await store.write(_alice, saved([1]));
      expect(store.read(_bob), isNull);
      expect(store.read('http://other.test|alice'), isNull);
    });

    test('unreadable data reads as nothing saved', () async {
      SharedPreferences.setMockInitialValues({'playback.queue': '{nope'});
      final store = PrefsQueueStore(await SharedPreferences.getInstance());
      expect(store.read(_alice), isNull);
    });
  });

  group('QueueKeeper', () {
    late FakeAudioPlatform platform;
    late TempoAudioHandler handler;
    late MemoryQueueStore store;
    final keepers = <QueueKeeper>[];

    QueueKeeper keeper({String scope = _alice}) {
      final k = QueueKeeper(
        handler: handler,
        store: store,
        scope: scope,
        saveEvery: const Duration(seconds: 15),
      );
      keepers.add(k);
      return k;
    }

    setUp(() async {
      platform = FakeAudioPlatform.install();
      handler = TempoAudioHandler(eqStore: FakeEqStore());
      await handler.setServer(Uri.parse('http://tempo.test:8081'));
      store = MemoryQueueStore();
    });

    tearDown(() {
      for (final k in keepers) {
        k.stop();
      }
      keepers.clear();
    });

    test('a started queue is saved with its ids and index', () async {
      final k = keeper();
      await k.start();
      await handler.loadQueue([trackModel(3), trackModel(1), trackModel(2)], 1);
      await settle();
      final saved = store.read(_alice)!;
      expect(saved.ids, [3, 1, 2]);
      expect(saved.index, 1);
    });

    test('a track added later is saved too', () async {
      final k = keeper();
      await k.start();
      await handler.loadQueue([trackModel(1), trackModel(2)], 0);
      await settle();
      await handler.appendToQueue([trackModel(4)]);
      await settle();
      expect(store.read(_alice)!.ids, [1, 2, 4]);
    });

    test('flush saves the index the player is on', () async {
      final k = keeper();
      await k.start();
      await handler.loadQueue([trackModel(1), trackModel(2), trackModel(3)], 0);
      await settle();
      handler.skipToIndex(2);
      await settle();
      await k.flush();
      expect(store.read(_alice)!.index, 2);
    });

    test('does not write on every position tick', () async {
      final k = keeper();
      await k.start();
      await handler.loadQueue([trackModel(1), trackModel(2)], 0);
      await settle();
      final writes = store.writes;
      await settle();
      await settle();
      expect(store.writes, writes);
    });

    test('restores the queue paused after a relaunch', () async {
      await store.write(
        _alice,
        saved([2, 3, 4], index: 1, position: const Duration(seconds: 61)),
      );
      await keeper().start();
      await settle();
      expect(handler.tracks.map((t) => t.id), [2, 3, 4]);
      expect(handler.currentIndex, 1);
      expect(handler.currentTrack?.id, 3);
      expect(handler.mediaItem.value?.id, '3');
      expect(platform.initialPositions.last, const Duration(seconds: 61));
      expect(handler.player.playing, isFalse);
      expect(handler.playbackState.value.playing, isFalse);
    });

    test('restoring does not rewrite the store', () async {
      await store.write(_alice, saved([2, 3], index: 1));
      final before = store.writes;
      await keeper().start();
      await settle();
      expect(store.writes, before);
    });

    String streamOf(int id) =>
        MediaUrls(Uri.parse('http://tempo.test:8081')).stream(id).toString();

    test('restoring asks the server for nothing', () async {
      await store.write(_alice, saved([2, 3, 4], index: 1));
      await keeper().start();
      await settle();
      expect(handler.tracks.map((t) => t.title), [
        'Track 2',
        'Track 3',
        'Track 4',
      ]);
      expect(platform.loadedUrls, hasLength(1), reason: 'one load, no probing');
    });

    test(
      'a current track that will not load is dropped, the rest stay',
      () async {
        platform.failing.add(streamOf(3));
        await store.write(
          _alice,
          saved([2, 3, 4], index: 1, position: const Duration(seconds: 5)),
        );
        await keeper().start();
        await settle();
        expect(handler.tracks.map((t) => t.id), [2, 4]);
        expect(handler.currentTrack?.id, 4);
        expect(platform.initialPositions.last, Duration.zero);
        expect(store.read(_alice)!.ids, [2, 4], reason: 'saved without it');
      },
    );

    test('a track that fails when it comes up is dropped', () async {
      platform.failing.add(streamOf(3));
      await store.write(_alice, saved([2, 3, 4]));
      await keeper().start();
      await settle();
      expect(handler.tracks.map((t) => t.id), [2, 3, 4]);
      handler.skipToIndex(1);
      await settle();
      expect(handler.tracks.map((t) => t.id), [2, 4]);
      expect(handler.currentTrack?.id, 4);
      expect(store.read(_alice)!.ids, [2, 4]);
    });

    test('a track that played is not dropped when it fails later', () async {
      await store.write(_alice, saved([2, 3, 4]));
      await keeper().start();
      await settle();
      handler.skipToIndex(1);
      await settle();
      platform.failing.add(streamOf(3));
      handler.skipToIndex(0);
      await settle();
      handler.skipToIndex(1);
      await settle();
      expect(handler.tracks.map((t) => t.id), contains(3));
    });

    test(
      'with the server out of reach nothing loads and the save stays',
      () async {
        platform.failing.addAll([
          for (final id in [2, 3, 4, 5]) streamOf(id),
        ]);
        await store.write(_alice, saved([2, 3, 4, 5]));
        await keeper().start();
        await settle();
        expect(handler.hasQueue, isFalse);
        expect(store.read(_alice)!.ids, [2, 3, 4, 5]);
      },
    );

    test('an empty queue is a no-op', () async {
      await keeper().start();
      await settle();
      expect(handler.hasQueue, isFalse);
      expect(platform.loadedUrls, isEmpty);
      expect(store.writes, 0);
    });

    test('another user finds nothing to restore', () async {
      await store.write(_alice, saved([1, 2]));
      await keeper(scope: _bob).start();
      await settle();
      expect(handler.hasQueue, isFalse);
    });

    test('does not replace what was started before the restore ran', () async {
      await store.write(_alice, saved([1, 2]));
      await handler.loadQueue([trackModel(5)], 0);
      await settle();
      await keeper().start();
      await settle();
      expect(handler.tracks.map((t) => t.id), [5]);
    });

    test('clearing the queue forgets it', () async {
      final k = keeper();
      await k.start();
      await handler.loadQueue([trackModel(1), trackModel(2)], 0);
      await settle();
      expect(store.read(_alice), isNotNull);
      await handler.clearQueue();
      await settle();
      expect(store.read(_alice), isNull);
    });

    test('after stop the store is left alone', () async {
      final k = keeper();
      await k.start();
      await handler.loadQueue([trackModel(1)], 0);
      await settle();
      k.stop();
      final writes = store.writes;
      await handler.setSession(null);
      await settle();
      expect(store.writes, writes);
      expect(store.read(_alice)!.ids, [1]);
    });
  });
}
