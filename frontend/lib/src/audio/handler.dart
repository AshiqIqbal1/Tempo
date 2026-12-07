import 'dart:async';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:tempo/src/api/media_urls.dart';
import 'package:tempo/src/audio/eq_store.dart';
import 'package:tempo/src/audio/interruptions.dart';
import 'package:tempo/src/audio/stream_quality.dart';
import 'package:tempo/src/models/track.dart';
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
      artUri: withArt ? urls.thumbnailFor(t) : null,
      // The notification and lock screen fetch this themselves, so they need
      // the session too.
      artHeaders: withArt && urls.headers.isNotEmpty ? urls.headers : null,
      extras: withArt
          ? {
              'artUrl': urls.artFor(t).toString(),
              'thumbUrl': urls.thumbnailFor(t).toString(),
              'accent': t.accent,
            }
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

/// The shuffle order of the queue. It differs from the default in one way:
/// tracks inserted as "play next" go right after the current track in the
/// play order, where the default scatters new tracks at random.
class _QueueShuffleOrder extends DefaultShuffleOrder {
  int? _after;

  /// The next [insert] puts its tracks after the track at queue position
  /// [current] in the play order.
  void placeNextAfter(int current) => _after = current;

  @override
  void insert(int index, int count) {
    final after = _after;
    _after = null;
    if (after == null) {
      super.insert(index, count);
      return;
    }
    for (var i = 0; i < indices.length; i++) {
      if (indices[i] >= index) indices[i] += count;
    }
    final at = indices.indexOf(after);
    indices.insertAll(at < 0 ? indices.length : at + 1, [
      for (var i = 0; i < count; i++) index + i,
    ]);
  }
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
  /// [interruptions] and [becomingNoisy] stand in for the phone's audio
  /// session in tests.
  TempoAudioHandler({
    EqStore? eqStore,
    Stream<AudioInterruptionEvent>? interruptions,
    Stream<void>? becomingNoisy,
  }) : _eqStore = eqStore ?? EqStore() {
    _listenToPlaybackState();
    _listenToAudioSession(interruptions, becomingNoisy);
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

  /// The music is its own audio, whatever else the app asks the audio session
  /// for. [AudioPlayer] would copy the session's attributes (voice mode sets
  /// speech ones), and each change starts a new Android audio session, which
  /// drops the equalizer. Its own handling of interruptions would change the
  /// volume (see [MusicInterruptions]). Both are done here instead.
  late final _player = AudioPlayer(
    audioPipeline: AudioPipeline(androidAudioEffects: [_equalizer]),
    handleInterruptions: false,
    androidApplyAudioAttributes: false,
  );
  AudioPlayer get player => _player;

  late final _interruptions = MusicInterruptions(
    isPlaying: () => _player.playing,
    pause: _player.pause,
    play: _player.play,
  );

  void _listenToAudioSession(
    Stream<AudioInterruptionEvent>? interruptions,
    Stream<void>? becomingNoisy,
  ) {
    unawaited(
      _player.setAndroidAudioAttributes(
        const AndroidAudioAttributes(
          contentType: AndroidAudioContentType.music,
          usage: AndroidAudioUsage.media,
        ),
      ),
    );
    if (interruptions != null || becomingNoisy != null) {
      interruptions?.listen(_interruptions.onInterruption);
      becomingNoisy?.listen((_) => _interruptions.onBecomingNoisy());
      return;
    }
    AudioSession.instance
        .then((session) {
          session.interruptionEventStream.listen(_interruptions.onInterruption);
          session.becomingNoisyEventStream.listen(
            (_) => _interruptions.onBecomingNoisy(),
          );
        })
        .catchError((Object _) {
          // No audio session on this platform: the music plays on regardless.
        });
  }

  final List<TrackModel> _tracks = [];
  _QueueShuffleOrder _shuffleOrder = _QueueShuffleOrder();
  List<TrackModel> get tracks => List.unmodifiable(_tracks);

  bool get hasQueue => _tracks.isNotEmpty;

  MediaUrls? _urls;
  String? _token;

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
    _urls = baseUrl == null ? null : MediaUrls(baseUrl, token: _token);
    if (previous != null && _tracks.isNotEmpty) await _clearQueue();
  }

  /// Sets the session token that every stream and artwork request carries.
  /// Signing out (a null token) stops playback and empties the queue, since
  /// the server would refuse the rest of it. A new token keeps the queue; it
  /// reaches the streams of queues built from now on.
  Future<void> setSession(String? token) async {
    if (token == _token) return;
    final signedOut = token == null;
    _token = token;
    final base = _urls?.baseUrl;
    _urls = base == null ? null : MediaUrls(base, token: token);
    if (signedOut && _tracks.isNotEmpty) await _clearQueue();
  }

  Future<void> _clearQueue() async {
    _tracks.clear();
    _restoredIds.clear();
    queue.add(const []);
    mediaItem.add(null);
    await _player.stop();
    await _player.clearAudioSources();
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
    _player.playbackEventStream.listen((event) {
      if (event.processingState == ProcessingState.ready) _markPlayable();
      _broadcastState();
    });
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
  Future<void> pause() {
    _interruptions.userPaused();
    return _player.pause();
  }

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
    _restoredIds.clear();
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

    final sources = tracks.map(_sourceFor).toList();
    try {
      _shuffleOrder = _QueueShuffleOrder();
      await _player.setAudioSources(
        sources,
        initialIndex: start,
        preload: false,
        shuffleOrder: _shuffleOrder,
      );
    } on PlayerInterruptedException {
      return;
    } on PlayerException {
      return;
    }
    unawaited(_player.play());
    unawaited(_restoreEqualizer());
  }

  /// Plays [tracks] mixed up: it starts on a random one and turns shuffle on,
  /// so the rest follow in a shuffled order. [random] is for tests.
  Future<void> loadShuffled(List<TrackModel> tracks, [Random? random]) async {
    if (tracks.isEmpty) return;
    await loadQueue(tracks, (random ?? Random()).nextInt(tracks.length));
    await setShuffleEnabled(true);
  }

  /// Ids of tracks that came back from the last launch and have not played
  /// since. One that fails to load is dropped from the queue, so a track the
  /// server no longer has never blocks the rest.
  final Set<int> _restoredIds = {};
  bool _restoring = false;

  /// Loads [tracks] with the one at [index] current and the player at
  /// [position], and leaves it paused. This is how a queue from the last
  /// launch comes back: nothing plays until the listener asks. A track that
  /// will not load is dropped and the next one takes its place, until
  /// [_maxConsecutiveFailures] in a row fail, which means the server is out
  /// of reach: then no queue is loaded and the saved copy is left alone.
  Future<void> restoreQueue(
    List<TrackModel> tracks,
    int index,
    Duration position,
  ) async {
    _restoring = true;
    try {
      await _restore(tracks, index, position);
    } finally {
      _restoring = false;
    }
  }

  Future<void> _restore(
    List<TrackModel> tracks,
    int index,
    Duration position,
  ) async {
    final remaining = List.of(tracks);
    var start = index;
    var at = position;
    for (var failures = 0; remaining.isNotEmpty; failures++) {
      start = start.clamp(0, remaining.length - 1);
      _tracks
        ..clear()
        ..addAll(remaining);
      _restoredIds
        ..clear()
        ..addAll(remaining.map((t) => t.id));
      _consecutiveFailures = 0;
      mediaItem.add(mediaItemFor(remaining[start], _media));
      try {
        _shuffleOrder = _QueueShuffleOrder();
        await _player.setAudioSources(
          remaining.map(_sourceFor).toList(),
          initialIndex: start,
          initialPosition: at,
          // Loaded now, unlike a queue the listener starts, so the player
          // reports the restored track and position before anything plays.
          shuffleOrder: _shuffleOrder,
        );
        unawaited(_restoreEqualizer());
        return;
      } on PlayerInterruptedException {
        return;
      } on PlayerException {
        if (failures + 1 >= _maxConsecutiveFailures) break;
        remaining.removeAt(start);
        at = Duration.zero;
      }
    }
    _tracks.clear();
    _restoredIds.clear();
    mediaItem.add(null);
    await _player.clearAudioSources();
  }

  AudioSource _sourceFor(TrackModel t) {
    final media = _media;
    return AudioSource.uri(
      media.stream(t.id, quality: _quality),
      headers: media.headers.isEmpty ? null : media.headers,
    );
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

  /// The track that is ready to play is on the server, so it is no longer a
  /// restored track that may have gone.
  void _markPlayable() {
    final current = currentTrack;
    if (current != null) _restoredIds.remove(current.id);
  }

  void _onPlayerError(PlayerException error) {
    if (error.code == _interruptedErrorCode) return;
    // restoreQueue handles the failures of its own load.
    if (_restoring) return;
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
    // A track from the last launch that cannot be played is taken out of the
    // queue once the player has moved off it.
    Future<void> dropIfRestored() async {
      if (track == null || index == null) return;
      if (!_restoredIds.remove(track.id)) return;
      if (index < _tracks.length && _tracks[index].id == track.id) {
        await removeFromQueue(index);
      }
    }

    if (action == ErrorAction.skip) {
      try {
        await _player.seek(Duration.zero, index: next);
        await dropIfRestored();
        return;
      } catch (_) {
        // fall through to stop
      }
    }
    _consecutiveFailures = 0;
    await _player.stop();
    await dropIfRestored();
  }

  Future<void> appendToQueue(List<TrackModel> newTracks) async {
    _tracks.addAll(newTracks);
    _player.addAudioSources(newTracks.map(_sourceFor).toList());
  }

  /// Puts [newTracks] right after the track that is playing, in the order they
  /// will actually play (shuffle aware). With nothing queued it starts them.
  Future<void> insertNext(List<TrackModel> newTracks) async {
    if (newTracks.isEmpty) return;
    final current = _player.currentIndex;
    if (_tracks.isEmpty || current == null) {
      await loadQueue(newTracks, 0);
      return;
    }
    final at = (current + 1).clamp(0, _tracks.length);
    _tracks.insertAll(at, newTracks);
    _shuffleOrder.placeNextAfter(current);
    await _player.insertAudioSources(at, newTracks.map(_sourceFor).toList());
  }

  /// Stops and empties the queue.
  Future<void> clearQueue() => _clearQueue();

  bool get shuffleEnabled => _player.shuffleModeEnabled;

  /// Turns shuffle on or off. Turning it on mixes the queue again, with the
  /// track that is playing first.
  Future<void> setShuffleEnabled(bool on) async {
    await _player.setShuffleModeEnabled(on);
    if (on) await _player.shuffle();
  }

  LoopMode get loopMode => _player.loopMode;

  Future<void> setLoopMode(LoopMode mode) => _player.setLoopMode(mode);

  /// The player's own volume, 0 to 1, on top of the phone's.
  double get volumeLevel => _player.volume;

  Future<void> setVolumeLevel(double volume) =>
      _player.setVolume(volume.clamp(0.0, 1.0));

  void toggleShuffle() {
    _player.setShuffleModeEnabled(!_player.shuffleModeEnabled);
  }

  void cycleLoopMode() {
    final modes = [LoopMode.off, LoopMode.all, LoopMode.one];
    final next = (modes.indexOf(_player.loopMode) + 1) % modes.length;
    _player.setLoopMode(modes[next]);
  }

  int? get currentIndex => _player.currentIndex;

  /// How far into the current track the player is.
  Duration get position => _player.position;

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
