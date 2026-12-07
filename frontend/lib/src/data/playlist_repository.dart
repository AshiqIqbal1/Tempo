import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/models/json.dart';
import 'package:tempo/src/models/playlist.dart';
import 'package:tempo/src/models/smart_rules.dart';
import 'package:tempo/src/models/track.dart';

/// Playlists on the current server.
class PlaylistRepository {
  PlaylistRepository(this._api);

  final ApiClient _api;

  Future<List<PlaylistModel>> playlists() =>
      _api.getList('/playlists', PlaylistModel.tryParse);

  /// Makes a playlist and returns its id, or null when the server does not
  /// say.
  Future<int?> create(String name) async {
    final body = await _api.postJson('/playlists', {'name': name});
    return body is Map<String, dynamic> ? readInt(body, 'id') : null;
  }

  Future<void> delete(int playlistId) => _api.delete('/playlists/$playlistId');

  Future<List<TrackModel>> tracks(
    int playlistId, {
    required int limit,
    required int offset,
  }) => _api.getList(
    '/playlists/$playlistId/tracks',
    TrackModel.tryParse,
    query: {'limit': '$limit', 'offset': '$offset'},
  );

  /// Whether the playlist already holds the track, read a page at a time.
  Future<bool> contains(int playlistId, int trackId) async {
    const page = 500;
    for (var offset = 0; ; offset += page) {
      final got = await tracks(playlistId, limit: page, offset: offset);
      if (got.any((t) => t.id == trackId)) return true;
      if (got.length < page) return false;
    }
  }

  Future<void> addTrack(int playlistId, int trackId) async {
    await _api.postJson('/playlists/$playlistId/tracks', {'track_id': trackId});
  }

  Future<void> removeTrack(int playlistId, int trackId) =>
      _api.delete('/playlists/$playlistId/tracks/$trackId');

  /// How many playlists one page of the v1 list holds, the most it allows.
  static const _listPage = 500;

  /// The smart playlists the reader can open, in the order the server lists
  /// them: the built-in ones first, then the reader's own by name. The
  /// ordinary playlists in the same list are left to [playlists].
  ///
  /// A server that has no such route is older than smart playlists, and has
  /// none, so a 404 is an empty list. Any other failure is thrown.
  Future<List<PlaylistModel>> smartPlaylists() async {
    final smart = <PlaylistModel>[];
    String? after;
    try {
      do {
        final page = await _page('/api/v1/playlists', {
          'limit': '$_listPage',
          'after': ?after,
        });
        for (final item in page.items) {
          if (item is! Map<String, dynamic>) continue;
          final playlist = PlaylistModel.tryParse(item);
          if (playlist != null && playlist.smart) smart.add(playlist);
        }
        after = page.next;
      } while (after != null);
    } on HttpStatusException catch (e) {
      if (e.statusCode == 404) return const [];
      rethrow;
    }
    return smart;
  }

  /// One page of the tracks of a smart playlist, [after] being the `next`
  /// of the page before. A smart playlist is read live, so it is paged by the
  /// server's cursor and not by offset.
  Future<({List<TrackModel> tracks, String? next})> smartTracks(
    int playlistId, {
    String? after,
    required int limit,
  }) async {
    final page = await _page('/api/v1/playlists/$playlistId/tracks', {
      'limit': '$limit',
      'after': ?after,
    });
    return (
      tracks: [
        for (final item in page.items)
          if (item is Map<String, dynamic>) ?TrackModel.tryParse(item),
      ],
      next: page.next,
    );
  }

  /// How many tracks [rules] keep for the reader, without saving anything.
  Future<int> previewSmart(SmartRules rules) async {
    final body = await _api.postJson('/api/v1/smart-playlists/preview', {
      'rules': rules.toJson(),
    });
    final count = body is Map<String, dynamic> ? readInt(body, 'count') : null;
    if (count == null) throw const BadResponseException();
    return count;
  }

  /// Saves a smart playlist for the reader and returns it, or null when the
  /// server does not describe it.
  Future<PlaylistModel?> createSmart(String name, SmartRules rules) async {
    final body = await _api.postJson('/api/v1/smart-playlists', {
      'name': name,
      'rules': rules.toJson(),
    });
    return body is Map<String, dynamic> ? PlaylistModel.tryParse(body) : null;
  }

  /// Renames a smart playlist of the reader's and replaces its rules.
  Future<PlaylistModel?> updateSmart(
    int playlistId,
    String name,
    SmartRules rules,
  ) async {
    final body = await _api.patchJson('/api/v1/smart-playlists/$playlistId', {
      'name': name,
      'rules': rules.toJson(),
    });
    return body is Map<String, dynamic> ? PlaylistModel.tryParse(body) : null;
  }

  Future<void> deleteSmart(int playlistId) =>
      _api.delete('/api/v1/playlists/$playlistId');

  /// One page of a v1 list: `{"items": [...], "next": "..."}`. A `next` that
  /// is null or empty is the last page.
  Future<({List<Object?> items, String? next})> _page(
    String path,
    Map<String, String> query,
  ) async {
    final body = await _api.getJson(path, query: query);
    if (body is! Map<String, dynamic>) throw const BadResponseException();
    final items = body['items'];
    final next = body['next'];
    return (
      items: items is List ? items : const <Object?>[],
      next: next is String && next.isNotEmpty ? next : null,
    );
  }
}
