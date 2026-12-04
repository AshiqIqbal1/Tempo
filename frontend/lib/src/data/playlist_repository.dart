import 'package:frontend/src/api/api_client.dart';
import 'package:frontend/src/models/playlist.dart';
import 'package:frontend/src/models/track.dart';

/// Playlists on the current server.
class PlaylistRepository {
  PlaylistRepository(this._api);

  final ApiClient _api;

  Future<List<PlaylistModel>> playlists() =>
      _api.getList('/playlists', PlaylistModel.tryParse);

  Future<void> create(String name) async {
    await _api.postJson('/playlists', {'name': name});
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
