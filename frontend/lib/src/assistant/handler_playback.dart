import 'dart:async';
import 'dart:math';

import 'package:just_audio/just_audio.dart';
import 'package:tempo/src/assistant/playback.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/models/track.dart';

/// [PlaybackPort] over the app's audio handler, so the assistant moves the
/// same player the rest of the app does.
class HandlerPlayback implements PlaybackPort {
  HandlerPlayback(this._handler, {Random? random})
    : _random = random ?? Random();

  final TempoAudioHandler _handler;
  final Random _random;

  AudioPlayer get _player => _handler.player;

  @override
  PlayerSnapshot snapshot() => PlayerSnapshot(
    queue: _handler.tracks,
    index: _handler.hasQueue ? _player.currentIndex : null,
    position: _player.position,
    playing: _player.playing,
    shuffle: _handler.shuffleEnabled,
    repeat: switch (_handler.loopMode) {
      LoopMode.off => RepeatSetting.off,
      LoopMode.all => RepeatSetting.all,
      LoopMode.one => RepeatSetting.one,
    },
    volume: _handler.volumeLevel,
  );

  @override
  Future<void> playNow(List<TrackModel> tracks, {bool shuffle = false}) async {
    if (tracks.isEmpty) return;
    final start = shuffle ? _random.nextInt(tracks.length) : 0;
    await _handler.loadQueue(tracks, start);
    if (shuffle) await _handler.setShuffleEnabled(true);
  }

  @override
  Future<void> playNext(List<TrackModel> tracks) => _handler.insertNext(tracks);

  @override
  Future<void> append(List<TrackModel> tracks) =>
      _handler.appendToQueue(tracks);

  @override
  Future<void> pause() => _handler.pause();

  // just_audio's play() completes when playback pauses or ends, so it is not
  // waited for.
  @override
  Future<void> resume() async => unawaited(_handler.play());

  @override
  Future<void> next() => _handler.skipToNext();

  @override
  Future<void> previous() => _handler.skipToPrevious();

  @override
  Future<void> stop() => _handler.stop();

  @override
  Future<void> clearQueue() => _handler.clearQueue();

  @override
  Future<void> seek(Duration position) => _handler.seek(position);

  @override
  Future<void> setVolume(double volume) => _handler.setVolumeLevel(volume);

  @override
  Future<void> setShuffle(bool on) => _handler.setShuffleEnabled(on);

  @override
  Future<void> setRepeat(RepeatSetting repeat) =>
      _handler.setLoopMode(switch (repeat) {
        RepeatSetting.off => LoopMode.off,
        RepeatSetting.all => LoopMode.all,
        RepeatSetting.one => LoopMode.one,
      });

  @override
  Future<void> restore(PlayerSnapshot s) async {
    if (!s.hasQueue) {
      await _handler.clearQueue();
      return;
    }
    final index = (s.index ?? 0).clamp(0, s.queue.length - 1);
    final sameQueue =
        _player.processingState != ProcessingState.idle &&
        _sameTracks(_handler.tracks, s.queue);
    if (sameQueue) {
      await _player.seek(s.position, index: index);
    } else {
      await _handler.loadQueue(s.queue, index);
      if (s.position > Duration.zero) await _player.seek(s.position);
    }
    await _player.setShuffleModeEnabled(s.shuffle);
    await setRepeat(s.repeat);
    await _handler.setVolumeLevel(s.volume);
    if (s.playing) {
      unawaited(_handler.play());
    } else {
      await _handler.pause();
    }
  }

  static bool _sameTracks(List<TrackModel> a, List<TrackModel> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id) return false;
    }
    return true;
  }
}
