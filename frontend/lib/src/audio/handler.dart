import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:frontend/src/api/media_urls.dart';
import 'package:frontend/src/audio/eq_store.dart';
import 'package:frontend/src/audio/stream_quality.dart';
import 'package:frontend/src/models/track.dart';
import 'package:just_audio/just_audio.dart';

/// Notification and lock-screen item for [t]. Uses the small thumbnail so the
/// system does not download and decode the full-size cover; the full-size
/// cover for the in-app player is in `extras['artUrl']`.
MediaItem mediaItemFor(TrackModel t, MediaUrls urls, {bool withArt = true}) =>
    MediaItem(
      id: t.id.toString(),
      title: t.title,
      artist: t.artist,
      album: t.album,
      artUri: withArt ? urls.thumbnail(t.id) : null,
      extras: withArt
          ? {'artUrl': urls.art(t.id).toString(), 'accent': t.accent}
          : null,
      duration: t.durationValue,
    );

/// Queue positions that play after [currentIndex], given the player's play
/// order ([effectiveIndices], which follows the shuffle order).
List<int> upcomingIndices(List<int> effectiveIndices, int? currentIndex) {
  if (currentIndex == null) return const [];
  final pos = effectiveIndices.indexOf(currentIndex);
  if (pos < 0) return const [];
  return effectiveIndices.sublist(pos + 1);
}

class QueueEntry {
  final int index;
  final TrackModel track;
  const QueueEntry(this.index, this.track);
}

/// The song the player will actually play after [current], given the repeat
/// [loop] mode. [upcoming] is what follows [current] in play order and
/// [first] is where the play order starts, which repeat all wraps back to.
QueueEntry? nextToPlay(
  LoopMode loop,
  QueueEntry? current,
  List<QueueEntry> upcoming,
  QueueEntry? first,
) {
  if (current == null) return null;
  if (loop == LoopMode.one) return current;
  if (upcoming.isNotEmpty) return upcoming.first;
  return loop == LoopMode.all ? first : null;
}

enum ErrorAction { skip, stop }

const _maxConsecutiveFailures = 3;

/// What to do after a track fails: move on to the next track, but stop after
/// [_maxConsecutiveFailures] failures in a row so an unreachable server does
/// not spin through the whole queue.
ErrorAction errorActionFor({required int failures, required bool hasNext}) =>
    hasNext && failures < _maxConsecutiveFailures
    ? ErrorAction.skip
    : ErrorAction.stop;

class TempoAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  TempoAudioHandler({EqStore? eqStore}) : _eqStore = eqStore ?? EqStore() {
    _listenToPlaybackState();
  }

  /// Code just_audio reports when a newer load replaces one in progress.
  static const _interruptedErrorCode = 10000000;

  final EqStore _eqStore;
  final _errors = StreamController<String>.broadcast();
  int _consecutiveFailures = 0;

  /// Human readable messages for tracks that could not be played.
  Stream<String> get playbackErrors => _errors.stream;

  final _equalizer = AndroidEqualizer();
  AndroidEqualizer get equalizer => _equalizer;

  late final _player = AudioPlayer(
    audioPipeline: AudioPipeline(androidAudioEffects: [_equalizer]),
  );
  AudioPlayer get player => _player;

  final List<TrackModel> _tracks = [];
  List<TrackModel> get tracks => List.unmodifiable(_tracks);

  bool get hasQueue => _tracks.isNotEmpty;

  MediaUrls? _urls;

  StreamQuality _quality = StreamQuality.original;

  /// The quality new tracks are streamed at.
  StreamQuality get streamQuality => _quality;

  /// Sets the quality for queues built from now on, and for tracks added to
  /// a queue. A queue already loaded keeps the quality it was built with, so
  /// a network change never reloads or interrupts the track that is playing.
  void setStreamQuality(StreamQuality quality) => _quality = quality;

  MediaUrls get _media {
    final urls = _urls;
    if (urls == null) throw StateError('No server configured');
    return urls;
  }

  /// Points stream and artwork URLs at [baseUrl]. When the server changes
  /// while a queue is loaded, playback stops and the queue is cleared,
  /// because track ids from the old server mean nothing on the new one.
  Future<void> setServer(Uri? baseUrl) async {
    final previous = _urls?.baseUrl;
    if (previous == baseUrl) return;
    _urls = baseUrl == null ? null : MediaUrls(baseUrl);
    if (previous != null && _tracks.isNotEmpty) {
      _tracks.clear();
      queue.add(const []);
      mediaItem.add(null);
      await _player.stop();
      await _player.clearAudioSources();
    }
  }

  void _broadcastState() {
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (_player.playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        playing: _player.playing,
        processingState: {
          ProcessingState.idle: AudioProcessingState.idle,
          ProcessingState.loading: AudioProcessingState.loading,
          ProcessingState.buffering: AudioProcessingState.buffering,
          ProcessingState.ready: AudioProcessingState.ready,
          ProcessingState.completed: AudioProcessingState.completed,
        }[_player.processingState]!,
        updatePosition: _player.position,
        bufferedPosition: _player.bufferedPosition,
        shuffleMode: _player.shuffleModeEnabled
            ? AudioServiceShuffleMode.all
            : AudioServiceShuffleMode.none,
        repeatMode: {
          LoopMode.off: AudioServiceRepeatMode.none,
          LoopMode.one: AudioServiceRepeatMode.one,
          LoopMode.all: AudioServiceRepeatMode.all,
        }[_player.loopMode]!,
      ),
    );
  }

  void _listenToPlaybackState() {
    _player.playbackEventStream.listen((_) => _broadcastState());
    _player.errorStream.listen(_onPlayerError);
    _player.playingStream.listen((_) => _broadcastState());
    _player.processingStateStream.listen((state) {
      if (state == ProcessingState.ready) _consecutiveFailures = 0;
      _broadcastState();
    });

    _player.currentIndexStream.listen((index) {
      if (index == null || index >= _tracks.length) return;
      mediaItem.add(mediaItemFor(_tracks[index], _media));
    });

    _player.sequenceStateStream.listen((_) {
      queue.add(
        _tracks.map((t) => mediaItemFor(t, _media, withArt: false)).toList(),
      );
    });
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> skipToNext() => _player.seekToNext();

  @override
  Future<void> skipToPrevious() => _player.seekToPrevious();

  Future<void> loadQueue(List<TrackModel> tracks, int initialIndex) async {
    if (tracks.isEmpty) return;
    final start = initialIndex.clamp(0, tracks.length - 1);
    _tracks
      ..clear()
      ..addAll(tracks);
    _consecutiveFailures = 0;

    // Broadcast immediately so mini player + notification show up
    mediaItem.add(mediaItemFor(tracks[start], _media));

    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        playing: true,
        processingState: AudioProcessingState.loading,
        updatePosition: Duration.zero,
      ),
    );

    final sources = tracks
        .map((t) => AudioSource.uri(_media.stream(t.id, quality: _quality)))
        .toList();
    try {
      await _player.setAudioSources(
        sources,
        initialIndex: start,
        preload: false,
      );
    } on PlayerInterruptedException {
      return;
    } on PlayerException {
      return;
    }
    unawaited(_player.play());
    unawaited(_restoreEqualizer());
  }

  /// Applies the saved equalizer. The device equalizer exists only once audio
  /// is loading, so this runs after playback starts, not when the EQ sheet opens.
  Future<void> _restoreEqualizer() async {
    try {
      await restoreEqualizer(_eqStore, AndroidEqTarget(_equalizer));
    } catch (_) {
      // Unsupported platform or no audio session: playback is unaffected.
    }
  }

  void _onPlayerError(PlayerException error) {
    if (error.code == _interruptedErrorCode) return;
    unawaited(_handleFailedTrack(error.index ?? _player.currentIndex));
  }

  /// Reports a failed stream to the UI and skips to the next track, or stops
  /// when there is no next track or too many tracks failed in a row (see
  /// [errorActionFor]).
  Future<void> _handleFailedTrack(int? index) async {
    _consecutiveFailures++;

    final track = index != null && index < _tracks.length
        ? _tracks[index]
        : null;
    _errors.add(
      track == null
          ? 'Could not play this track. Check your connection to the server.'
          : 'Could not play "${track.title}". Check your connection to the server.',
    );

    final next = _player.nextIndex;
    final action = errorActionFor(
      failures: _consecutiveFailures,
      hasNext: next != null && next != index,
    );
    if (action == ErrorAction.skip) {
      try {
        await _player.seek(Duration.zero, index: next);
        return;
      } catch (_) {
        // fall through to stop
      }
    }
    _consecutiveFailures = 0;
    await _player.stop();
  }

  Future<void> appendToQueue(List<TrackModel> newTracks) async {
    _tracks.addAll(newTracks);
    final sources = newTracks
        .map((t) => AudioSource.uri(_media.stream(t.id, quality: _quality)))
        .toList();
    _player.addAudioSources(sources);
  }

  void toggleShuffle() {
    _player.setShuffleModeEnabled(!_player.shuffleModeEnabled);
  }

  void cycleLoopMode() {
    final modes = [LoopMode.off, LoopMode.all, LoopMode.one];
    final next = (modes.indexOf(_player.loopMode) + 1) % modes.length;
    _player.setLoopMode(modes[next]);
  }

  int? get currentIndex => _player.currentIndex;

  TrackModel? get currentTrack {
    final idx = _player.currentIndex;
    if (idx == null || idx >= _tracks.length) return null;
    return _tracks[idx];
  }

  /// Upcoming tracks in the order they will actually play (shuffle aware),
  /// with their position in the underlying queue.
  List<QueueEntry> get upcomingEntries {
    final indices = upcomingIndices(
      _player.effectiveIndices,
      _player.currentIndex,
    );
    return [
      for (final i in indices)
        if (i < _tracks.length) QueueEntry(i, _tracks[i]),
    ];
  }

  /// The song the player will play first, in play order (shuffle aware).
  QueueEntry? get firstEntry {
    final order = _player.effectiveIndices;
    if (order.isEmpty || order.first >= _tracks.length) return null;
    return QueueEntry(order.first, _tracks[order.first]);
  }

  /// The song that plays after the current one under repeat [loop].
  QueueEntry? nextEntry(LoopMode loop) {
    final index = currentIndex;
    final track = currentTrack;
    return nextToPlay(
      loop,
      index == null || track == null ? null : QueueEntry(index, track),
      upcomingEntries,
      firstEntry,
    );
  }

  void skipToIndex(int index) {
    _player.seek(Duration.zero, index: index);
  }

  /// Takes the track at [index] out of the queue. The returned future completes
  /// once the player has dropped it and reported its new positions.
  Future<void> removeFromQueue(int index) {
    if (index < 0 || index >= _tracks.length) return Future.value();
    _tracks.removeAt(index);
    return _player.removeAudioSourceAt(index);
  }
}
