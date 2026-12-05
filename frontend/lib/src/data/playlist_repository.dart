import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/models/json.dart';
import 'package:tempo/src/models/playlist.dart';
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

  Future<void> addTrack(int playlistId, int trackId) async {
    await _api.postJson('/playlists/$playlistId/tracks', {'track_id': trackId});
  }

  Future<void> removeTrack(int playlistId, int trackId) =>
      _api.delete('/playlists/$playlistId/tracks/$trackId');
}
