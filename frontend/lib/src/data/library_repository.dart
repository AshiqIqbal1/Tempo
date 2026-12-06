import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/models/artist_photos.dart';
import 'package:tempo/src/models/library.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/models/waveform.dart';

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

  /// One page of the whole library in id order, from the released `/tracks`
  /// route. A page shorter than [limit] is the last one.
  Future<List<TrackModel>> tracksPage({
    required int offset,
    required int limit,
  }) => _api.getList(
    '/tracks',
    TrackModel.tryParse,
    query: {'limit': '$limit', 'offset': '$offset'},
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

  /// The artist photo setting and its progress. Admins only: anyone else gets
  /// a 403.
  Future<ArtistPhotosStatus> artistPhotosStatus() async {
    final body = await _api.getJson('/api/v1/artist-photos');
    return ArtistPhotosStatus.tryParse(body) ??
        (throw const BadResponseException());
  }

  /// Turns the lookup of artist photos on or off, and returns the status.
  /// Turning it on sends artist names to the photo service.
  Future<ArtistPhotosStatus> setArtistPhotos({required bool enabled}) async {
    final body = await _api.putJson('/api/v1/artist-photos', {
      'enabled': enabled,
    });
    return ArtistPhotosStatus.tryParse(body) ??
        (throw const BadResponseException());
  }

  /// Asks the server to look up the artists that have no photo yet. A 409
  /// (the setting is off) is thrown.
  Future<PhotoRefresh> refreshArtistPhotos() async {
    final body = await _api.postJson('/api/v1/artist-photos/refresh');
    return switch (body) {
      {'status': 'already running'} => PhotoRefresh.alreadyRunning,
      _ => PhotoRefresh.started,
    };
  }

  Future<ScanStart> scan() async {
    final body = await _api.postJson('/scan');
    return switch (body) {
      {'status': 'already scanning'} => ScanStart.alreadyRunning,
      _ => ScanStart.started,
    };
  }
}
