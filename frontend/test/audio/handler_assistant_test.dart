import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:tempo/src/assistant/handler_playback.dart';
import 'package:tempo/src/assistant/playback.dart';
import 'package:tempo/src/audio/handler.dart';

import '../support/audio_platform.dart';
import '../support/fakes.dart';

Future<void> settle() async {
  for (var i = 0; i < 100; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TempoAudioHandler handler;
  late HandlerPlayback port;
  final five = [for (var id = 1; id <= 5; id++) trackModel(id)];

  setUp(() {
    FakeAudioPlatform.install();
    handler = TempoAudioHandler(eqStore: FakeEqStore());
    handler.setServer(Uri.parse('http://tempo.test:8081'));
    port = HandlerPlayback(handler);
  });

  List<int> upcoming() => [for (final e in handler.upcomingEntries) e.track.id];

  group('play next', () {
    test('goes right after the current track', () async {
      await handler.loadQueue(five, 1);
      await settle();
      await handler.insertNext([trackModel(8), trackModel(9)]);
      await settle();
      expect(handler.tracks.map((t) => t.id), [1, 2, 8, 9, 3, 4, 5]);
      expect(upcoming(), [8, 9, 3, 4, 5]);
    });

    test('goes next in the play order even with shuffle on', () async {
      for (var round = 0; round < 25; round++) {
        await handler.loadQueue(five, 0);
        await settle();
        await handler.setShuffleEnabled(true);
        await settle();
        await handler.insertNext([trackModel(8), trackModel(9)]);
        await settle();
        expect(upcoming().take(2), [8, 9], reason: 'round $round');
        expect(upcoming(), hasLength(6));
      }
    });

    test('with nothing queued it starts the tracks', () async {
      await handler.insertNext([trackModel(8)]);
      await settle();
      expect(handler.tracks.map((t) => t.id), [8]);
      expect(handler.player.playing, isTrue);
    });
  });

  group('player settings', () {
    test('shuffle, repeat and volume can be set and read', () async {
      await handler.loadQueue(five, 0);
      await settle();
      await handler.setShuffleEnabled(true);
      expect(handler.shuffleEnabled, isTrue);
      await handler.setLoopMode(LoopMode.all);
      expect(handler.loopMode, LoopMode.all);
      await handler.setVolumeLevel(0.3);
      expect(handler.volumeLevel, closeTo(0.3, 1e-9));
    });

    test('clearQueue empties the queue and stops', () async {
      await handler.loadQueue(five, 0);
      await settle();
      await handler.clearQueue();
      expect(handler.hasQueue, isFalse);
      expect(handler.player.playing, isFalse);
    });
  });

  group('the assistant\'s view of the player', () {
    test('a snapshot says what is queued, where and how', () async {
      await handler.loadQueue(five, 2);
      await settle();
      final s = port.snapshot();
      expect(s.queue.map((t) => t.id), [1, 2, 3, 4, 5]);
      expect(s.index, 2);
      expect(s.playing, isTrue);
      expect(s.shuffle, isFalse);
      expect(s.repeat, RepeatSetting.off);
      expect(s.volume, 1.0);
    });

    test('play now replaces the queue and plays', () async {
      await port.playNow([trackModel(7), trackModel(8)]);
      await settle();
      expect(handler.tracks.map((t) => t.id), [7, 8]);
      expect(handler.player.playing, isTrue);
    });

    test('play now with shuffle turns shuffle on', () async {
      await port.playNow(five, shuffle: true);
      await settle();
      expect(handler.shuffleEnabled, isTrue);
      expect(handler.tracks, hasLength(5));
    });

    test('pause, resume and skip move the real player', () async {
      await port.playNow(five);
      await settle();
      await port.pause();
      expect(handler.player.playing, isFalse);
      await port.resume();
      expect(handler.player.playing, isTrue);
      await port.next();
      await settle();
      expect(handler.player.currentIndex, 1);
      await port.previous();
      await settle();
      expect(handler.player.currentIndex, 0);
    });

    test('append adds to the end', () async {
      await port.playNow(five);
      await settle();
      await port.append([trackModel(9)]);
      await settle();
      expect(handler.tracks.last.id, 9);
    });

    test('restore brings back the old queue, track and play state', () async {
      await handler.loadQueue(five, 3);
      await settle();
      await handler.pause();
      final before = port.snapshot();
      expect(before.playing, isFalse);

      await port.playNow([trackModel(7), trackModel(8)]);
      await settle();
      await port.restore(before);
      await settle();

      expect(handler.tracks.map((t) => t.id), [1, 2, 3, 4, 5]);
      expect(handler.player.currentIndex, 3);
      expect(handler.player.playing, isFalse);
    });

    test('restore to an empty player clears the queue', () async {
      final before = port.snapshot();
      expect(before.queue, isEmpty);
      await port.playNow([trackModel(7)]);
      await settle();
      await port.restore(before);
      await settle();
      expect(handler.hasQueue, isFalse);
      expect(handler.player.playing, isFalse);
    });
  });
}
