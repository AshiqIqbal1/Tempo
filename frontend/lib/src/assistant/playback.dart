import 'package:tempo/src/models/track.dart';

enum RepeatSetting { off, all, one }

/// Everything about the player that Undo has to bring back.
class PlayerSnapshot {
  const PlayerSnapshot({
    required this.queue,
    required this.index,
    required this.position,
    required this.playing,
    required this.shuffle,
    required this.repeat,
    required this.volume,
  });

  final List<TrackModel> queue;

  /// Position of the current track in [queue], or null with no queue.
  final int? index;
  final Duration position;
  final bool playing;
  final bool shuffle;
  final RepeatSetting repeat;

  /// 0 to 1.
  final double volume;

  TrackModel? get current {
    final i = index;
    return i == null || i < 0 || i >= queue.length ? null : queue[i];
  }

  bool get hasQueue => queue.isNotEmpty;
}

/// What the assistant may do to the player. The app's audio handler is behind
/// it; tests use a stand-in.
abstract class PlaybackPort {
  PlayerSnapshot snapshot();

  /// Replaces the queue with [tracks] and plays. With [shuffle], shuffle is on
  /// and the first track is not necessarily the first of [tracks].
  Future<void> playNow(List<TrackModel> tracks, {bool shuffle = false});

  /// Puts [tracks] after the current track.
  Future<void> playNext(List<TrackModel> tracks);

  /// Adds [tracks] to the end of the queue.
  Future<void> append(List<TrackModel> tracks);

  Future<void> pause();
  Future<void> resume();
  Future<void> next();
  Future<void> previous();
  Future<void> stop();

  /// Stops and empties the queue.
  Future<void> clearQueue();
  Future<void> seek(Duration position);

  /// 0 to 1.
  Future<void> setVolume(double volume);
  Future<void> setShuffle(bool on);
  Future<void> setRepeat(RepeatSetting repeat);

  /// Puts the player back as [snapshot] found it.
  Future<void> restore(PlayerSnapshot snapshot);
}
