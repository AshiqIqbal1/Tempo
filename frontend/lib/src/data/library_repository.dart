import 'package:frontend/src/api/api_client.dart';
import 'package:frontend/src/models/library.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/models/waveform.dart';

/// What `POST /scan` reported.
enum ScanStart { started, alreadyRunning }

/// Tracks, artists, albums and scans on the current server.
class LibraryRepository {
  LibraryRepository(this._api);

  final ApiClient _api;

  Future<List<TrackModel>> shuffledTracks({required int limit}) => _api.getList(
    '/tracks/shuffle',
    TrackModel.tryParse,
    query: {'limit': '$limit'},
  );

  Future<List<TrackModel>> search(String query, {int limit = 30}) =>
      _api.getList(
        '/tracks/search',
        TrackModel.tryParse,
        query: {'q': query, 'limit': '$limit'},
      );

  Future<List<ArtistSummary>> artists() =>
      _api.getList('/artists', ArtistSummary.tryParse);

  Future<List<TrackModel>> artistTracks(String artist) => _api.getList(
    '/artists/tracks',
    TrackModel.tryParse,
    query: {'name': artist},
  );

  Future<List<TrackModel>> albumTracks(String album, String artist) =>
      _api.getList(
        '/albums/tracks',
        TrackModel.tryParse,
        query: {'album': album, 'artist': artist},
      );

  Future<List<AlbumSummary>> albums() =>
      _api.getList('/albums', AlbumSummary.tryParse);

  /// The waveform of one track. A 404 (no such track or file) is thrown.
  Future<Waveform> waveform(int trackId) async {
    final body = await _api.getJson('/api/v1/tracks/$trackId/waveform');
    return Waveform.parse(body);
  }

  Future<ScanStart> scan() async {
    final body = await _api.postJson('/scan');
    return switch (body) {
      {'status': 'already scanning'} => ScanStart.alreadyRunning,
      _ => ScanStart.started,
    };
  }
}
