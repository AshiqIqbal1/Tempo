import 'dart:async';

import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/audio/queue_store.dart';

/// Saves the play queue as it changes and puts it back, paused, on the next
/// launch, from what was saved, without asking the server. One keeper serves one signed-in user on one server ([scope]).
///
/// The queue is saved when it changes, when the player pauses, on [flush]
/// (the app going to the background) and every [saveEvery] while playing, but
/// never on position ticks.
class QueueKeeper {
  QueueKeeper({
    required this.handler,
    required this.store,
    required this.scope,
    this.saveEvery = const Duration(seconds: 15),
  });

  final TempoAudioHandler handler;
  final QueueStore store;
  final String scope;
  final Duration saveEvery;

  final _subs = <StreamSubscription<Object?>>[];
  Timer? _timer;
  bool _stopped = false;
  bool _hadQueue = false;

  /// Puts the saved queue back, then starts saving.
  Future<void> start() async {
    await _restore();
    if (_stopped) return;
    _hadQueue = handler.hasQueue;
    _subs.addAll([
      // The queue and the current track change through these two.
      handler.queue.listen((_) => _save()),
      handler.mediaItem.listen((_) => _save()),
      // Pausing is when the position is worth keeping.
      handler.playbackState
          .map((state) => state.playing)
          .distinct()
          .skip(1)
          .listen((_) => _save(force: true)),
    ]);
    _timer = Timer.periodic(saveEvery, (_) {
      if (handler.playbackState.value.playing) _save(force: true);
    });
  }

  Future<void> _restore() async {
    final saved = store.read(scope);
    if (saved == null || saved.tracks.isEmpty) return;
    // Something was already started, and it wins over the old queue.
    if (handler.hasQueue) return;
    await handler.restoreQueue(saved.tracks, saved.index, saved.position);
    if (_stopped) return;
    // Tracks that would not load were dropped on the way.
    await _write(force: false);
  }

  /// Saves the queue now.
  Future<void> flush() => _save(force: true);

  /// Stops saving. The saved queue stays for the next launch.
  void stop() {
    _stopped = true;
    _timer?.cancel();
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();
  }

  /// Saves the queue when it differs from what is kept, or always when
  /// [force] is set (the position moves without the queue changing).
  Future<void> _save({bool force = false}) async {
    if (_stopped) return;
    if (!handler.hasQueue) {
      // Emptied by the user: it must not come back on the next launch.
      if (_hadQueue) {
        _hadQueue = false;
        await store.clear();
      }
      return;
    }
    _hadQueue = true;
    await _write(force: force);
  }

  Future<void> _write({bool force = true}) async {
    final tracks = handler.tracks;
    final index = handler.currentIndex ?? 0;
    if (tracks.isEmpty || index >= tracks.length) return;
    final ids = [for (final t in tracks) t.id];
    final kept = store.read(scope);
    if (!force &&
        kept != null &&
        kept.index == index &&
        kept.ids.length == ids.length &&
        Iterable<int>.generate(
          ids.length,
        ).every((i) => kept.ids[i] == ids[i])) {
      return;
    }
    await store.write(
      scope,
      SavedQueue(tracks: tracks, index: index, position: handler.position),
    );
  }
}
