import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/models/track.dart';

/// The play queue as it is kept between launches: the tracks in order (with
/// the details the player shows, so the queue comes back with no request to
/// the server), which one was current, and how far into it the player was.
class SavedQueue {
  const SavedQueue({
    required this.tracks,
    required this.index,
    this.position = Duration.zero,
  });

  final List<TrackModel> tracks;
  final int index;
  final Duration position;

  List<int> get ids => [for (final t in tracks) t.id];

  Map<String, Object?> toJson() => {
    'tracks': [for (final t in tracks) t.toJson()],
    'index': index,
    'positionMs': position.inMilliseconds,
  };

  /// The queue in [json], or null when it is not one. Entries that are not
  /// tracks are skipped.
  static SavedQueue? tryParse(Object? json) {
    if (json is! Map) return null;
    final raw = json['tracks'];
    final index = json['index'];
    final ms = json['positionMs'];
    if (raw is! List || index is! int) return null;
    final tracks = <TrackModel>[
      for (final entry in raw)
        if (entry is Map<String, dynamic>) ?TrackModel.tryParse(entry),
    ];
    return SavedQueue(
      tracks: tracks,
      index: index,
      position: Duration(milliseconds: ms is int && ms > 0 ? ms : 0),
    );
  }
}

/// Where the last queue is kept. A queue belongs to one signed-in user on one
/// server, named by its scope, and is never handed to anyone else.
abstract interface class QueueStore {
  /// The queue saved for [scope], or null when there is none.
  SavedQueue? read(String scope);

  Future<void> write(String scope, SavedQueue queue);

  Future<void> clear();
}

/// Keeps the queue in shared preferences. It holds track details
/// and numbers, nothing that needs the secure storage the session uses.
class PrefsQueueStore implements QueueStore {
  PrefsQueueStore(this._prefs);

  static const _key = 'playback.queue';

  final SharedPreferences _prefs;

  @override
  SavedQueue? read(String scope) {
    final raw = _prefs.getString(_key);
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map || json['scope'] != scope) return null;
      return SavedQueue.tryParse(json);
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(String scope, SavedQueue queue) async {
    await _prefs.setString(
      _key,
      jsonEncode({'scope': scope, ...queue.toJson()}),
    );
  }

  @override
  Future<void> clear() async {
    await _prefs.remove(_key);
  }
}

/// Keeps the queue in memory only: what the app uses until `main` swaps in
/// [PrefsQueueStore], and what tests use.
class MemoryQueueStore implements QueueStore {
  String? _scope;
  SavedQueue? _queue;

  /// How many times the queue was written.
  int writes = 0;

  @override
  SavedQueue? read(String scope) => _scope == scope ? _queue : null;

  @override
  Future<void> write(String scope, SavedQueue queue) async {
    writes++;
    _scope = scope;
    _queue = queue;
  }

  @override
  Future<void> clear() async {
    _scope = null;
    _queue = null;
  }
}
