import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/api/api_client.dart';
import 'package:frontend/src/api/media_urls.dart';
import 'package:frontend/src/api/server_probe.dart';
import 'package:frontend/src/data/library_repository.dart';
import 'package:frontend/src/data/playlist_repository.dart';
import 'package:frontend/src/models/library.dart';
import 'package:frontend/src/models/playlist.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/services/server_config.dart';
import 'package:http/http.dart' as http;

/// The single HTTP client for the whole app, so connections are reused.
final httpClientProvider = Provider<http.Client>((ref) {
  final client = createHttpClient();
  ref.onDispose(client.close);
  return client;
});

Uri _requireServer(Ref ref) {
  final url = ref.watch(serverUrlProvider);
  if (url == null) throw StateError('No server configured');
  return url;
}

final apiClientProvider = Provider<ApiClient>(
  (ref) => ApiClient(
    httpClient: ref.watch(httpClientProvider),
    baseUrl: _requireServer(ref),
  ),
);

final mediaUrlsProvider = Provider<MediaUrls>(
  (ref) => MediaUrls(_requireServer(ref)),
);

final serverProbeProvider = Provider<ServerProbe>(
  (ref) => ServerProbe(ref.watch(httpClientProvider)),
);

final libraryRepositoryProvider = Provider<LibraryRepository>(
  (ref) => LibraryRepository(ref.watch(apiClientProvider)),
);

final playlistRepositoryProvider = Provider<PlaylistRepository>(
  (ref) => PlaylistRepository(ref.watch(apiClientProvider)),
);

/// How many random tracks the Library tab shows.
const libraryTrackCount = 150;

final libraryTracksProvider = FutureProvider.autoDispose<List<TrackModel>>(
  (ref) => ref
      .watch(libraryRepositoryProvider)
      .shuffledTracks(limit: libraryTrackCount),
);

/// Results for one search query. Each query has its own entry, so a screen
/// watching the current query never sees the answer to an older one.
final searchResultsProvider = FutureProvider.autoDispose
    .family<List<TrackModel>, String>(
      (ref, query) => ref.watch(libraryRepositoryProvider).search(query),
    );

final artistsProvider = FutureProvider.autoDispose<List<ArtistSummary>>(
  (ref) => ref.watch(libraryRepositoryProvider).artists(),
);

final albumsProvider = FutureProvider.autoDispose<List<AlbumSummary>>(
  (ref) => ref.watch(libraryRepositoryProvider).albums(),
);

final artistTracksProvider = FutureProvider.autoDispose
    .family<List<TrackModel>, String>(
      (ref, artist) =>
          ref.watch(libraryRepositoryProvider).artistTracks(artist),
    );

final albumTracksProvider = FutureProvider.autoDispose
    .family<List<TrackModel>, ({String album, String artist})>(
      (ref, key) => ref
          .watch(libraryRepositoryProvider)
          .albumTracks(key.album, key.artist),
    );

final playlistsProvider = FutureProvider.autoDispose<List<PlaylistModel>>(
  (ref) => ref.watch(playlistRepositoryProvider).playlists(),
);
