import 'package:tempo/src/assistant/playback.dart';
import 'package:tempo/src/models/track.dart';

/// A player that remembers what it was asked, with queue rules close enough to
/// the real one for the executor's tests.
class FakePlayback implements PlaybackPort {
  List<TrackModel> queue = [];
  int? index;
  Duration position = Duration.zero;
  bool playing = false;
  bool shuffle = false;
  RepeatSetting repeat = RepeatSetting.off;
  double volume = 1;

  final List<String> calls = [];

  /// Every volume the player was given, in order.
  final List<double> volumes = [];

  /// When set, the next call throws it.
  Object? failWith;

  void _call(String name) {
    calls.add(name);
    final error = failWith;
    if (error != null) {
      failWith = null;
      throw error;
    }
  }

  /// A queue that is already playing.
  void startWith(
    List<TrackModel> tracks, {
    int at = 0,
    Duration pos = Duration.zero,
    bool isPlaying = true,
  }) {
    queue = List.of(tracks);
    index = at;
    position = pos;
    playing = isPlaying;
    calls.clear();
  }

  @override
  PlayerSnapshot snapshot() => PlayerSnapshot(
    queue: List.of(queue),
    index: index,
    position: position,
    playing: playing,
    shuffle: shuffle,
    repeat: repeat,
    volume: volume,
  );

  @override
  Future<void> playNow(List<TrackModel> tracks, {bool shuffle = false}) async {
    _call('playNow');
    queue = List.of(tracks);
    index = 0;
    position = Duration.zero;
    playing = true;
    this.shuffle = shuffle || this.shuffle;
  }

  @override
  Future<void> playNext(List<TrackModel> tracks) async {
    _call('playNext');
    queue.insertAll((index ?? -1) + 1, tracks);
  }

  @override
  Future<void> append(List<TrackModel> tracks) async {
    _call('append');
    queue.addAll(tracks);
  }

  @override
  Future<void> pause() async {
    _call('pause');
    playing = false;
  }

  @override
  Future<void> resume() async {
    _call('resume');
    playing = true;
  }

  @override
  Future<void> next() async {
    _call('next');
    final i = index ?? 0;
    if (i < queue.length - 1) {
      index = i + 1;
      position = Duration.zero;
    }
  }

  @override
  Future<void> previous() async {
    _call('previous');
    final i = index ?? 0;
    if (i > 0) index = i - 1;
    position = Duration.zero;
  }

  @override
  Future<void> stop() async {
    _call('stop');
    playing = false;
    position = Duration.zero;
  }

  @override
  Future<void> clearQueue() async {
    _call('clearQueue');
    queue = [];
    index = null;
    position = Duration.zero;
    playing = false;
  }

  @override
  Future<void> seek(Duration to) async {
    _call('seek');
    position = to;
  }

  @override
  Future<void> setVolume(double value) async {
    _call('setVolume');
    volumes.add(value);
    volume = value;
  }

  @override
  Future<void> setShuffle(bool on) async {
    _call('setShuffle');
    shuffle = on;
  }

  @override
  Future<void> setRepeat(RepeatSetting mode) async {
    _call('setRepeat');
    repeat = mode;
  }

  @override
  Future<void> restore(PlayerSnapshot s) async {
    _call('restore');
    queue = List.of(s.queue);
    index = s.index;
    position = s.position;
    playing = s.playing;
    shuffle = s.shuffle;
    repeat = s.repeat;
    volume = s.volume;
  }
}
