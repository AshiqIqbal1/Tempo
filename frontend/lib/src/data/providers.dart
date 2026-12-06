import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/media_urls.dart';
import 'package:tempo/src/api/server_probe.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/auth/auth_repository.dart';
import 'package:tempo/src/auth/mfa_repository.dart';
import 'package:tempo/src/data/library_repository.dart';
import 'package:tempo/src/data/playlist_repository.dart';
import 'package:tempo/src/models/artist_photos.dart';
import 'package:tempo/src/models/library.dart';
import 'package:tempo/src/models/playlist.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/models/waveform.dart';
import 'package:tempo/src/services/server_config.dart';
import 'package:http/http.dart' as http;

/// The single HTTP client for the whole app, so connections are reused.
final httpClientProvider = Provider<http.Client>((ref) {
  final client = createHttpClient();
  ref.onDispose(client.close);
  return client;
});

/// The saved server. Only for screens shown once a server is saved.
final currentServerProvider = Provider<Uri>((ref) {
  final url = ref.watch(serverUrlProvider);
  if (url == null) throw StateError('No server configured');
  return url;
});

/// An API client for [server] that sends the signed-in user's token and
/// sends the user back to sign in when the server says it has expired.
ApiClient _apiFor(Ref ref, Uri server) {
  final auth = ref.read(authProvider.notifier);
  return ApiClient(
    httpClient: ref.watch(httpClientProvider),
    baseUrl: server,
    tokenReader: () => auth.token,
    onSessionExpired: auth.expire,
    onEnrollmentRequired: auth.requireEnrollment,
  );
}

final apiClientProvider = Provider<ApiClient>(
  (ref) => _apiFor(ref, ref.watch(currentServerProvider)),
);

final mediaUrlsProvider = Provider<MediaUrls>(
  (ref) => MediaUrls(ref.watch(currentServerProvider)),
);

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => AuthRepository(
    ref.watch(httpClientProvider),
    ref.watch(currentServerProvider),
  ),
);

final mfaRepositoryProvider = Provider<MfaRepository>(
  (ref) => MfaRepository(ref.watch(apiClientProvider)),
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

// The loaded data below is keyed by the server it comes from, so a screen
// never shows one server's data while another is saved.

/// How many random tracks the Library tab shows.
const libraryTrackCount = 150;

final libraryTracksProvider = FutureProvider.autoDispose
    .family<List<TrackModel>, Uri>(
      (ref, server) => LibraryRepository(
        _apiFor(ref, server),
      ).shuffledTracks(limit: libraryTrackCount),
    );

/// Results for one search query. Each query has its own entry, so a screen
/// watching the current query never sees the answer to an older one.
final searchResultsProvider = FutureProvider.autoDispose
    .family<List<TrackModel>, ({Uri server, String query})>(
      (ref, key) =>
          LibraryRepository(_apiFor(ref, key.server)).search(key.query),
    );

final artistsProvider = FutureProvider.autoDispose
    .family<List<ArtistSummary>, Uri>(
      (ref, server) => LibraryRepository(_apiFor(ref, server)).artists(),
    );

/// The artist photo setting. Only Settings asks, and only for an admin, so a
/// member's phone never makes this admin-only call.
final artistPhotosStatusProvider =
    FutureProvider.autoDispose<ArtistPhotosStatus>(
      (ref) => ref.watch(libraryRepositoryProvider).artistPhotosStatus(),
    );

final albumsProvider = FutureProvider.autoDispose
    .family<List<AlbumSummary>, Uri>(
      (ref, server) => LibraryRepository(_apiFor(ref, server)).albums(),
    );

final artistTracksProvider = FutureProvider.autoDispose
    .family<List<TrackModel>, ({Uri server, String artist})>(
      (ref, key) =>
          LibraryRepository(_apiFor(ref, key.server)).artistTracks(key.artist),
    );

final albumTracksProvider = FutureProvider.autoDispose
    .family<List<TrackModel>, ({Uri server, String album, String artist})>(
      (ref, key) => LibraryRepository(
        _apiFor(ref, key.server),
      ).albumTracks(key.album, key.artist),
    );

final playlistsProvider = FutureProvider.autoDispose
    .family<List<PlaylistModel>, Uri>(
      (ref, server) => PlaylistRepository(_apiFor(ref, server)).playlists(),
    );

/// The smart playlists of one server: the built-in ones, then the reader's
/// own. The ordinary playlists are [playlistsProvider].
final smartPlaylistsProvider = FutureProvider.autoDispose
    .family<List<PlaylistModel>, Uri>(
      (ref, server) =>
          PlaylistRepository(_apiFor(ref, server)).smartPlaylists(),
    );

/// What the Playlists tab lists: the smart playlists, then the ordinary ones.
/// Either list changing, or being refreshed, makes this one load again.
final playlistTabProvider = FutureProvider.autoDispose
    .family<List<PlaylistModel>, Uri>((ref, server) async {
      // Future.wait throws the error of the list that failed as it is, where a
      // record's wait would wrap it and hide the server's message.
      final lists = await Future.wait([
        ref.watch(smartPlaylistsProvider(server).future),
        ref.watch(playlistsProvider(server).future),
      ]);
      return [...lists[0], ...lists[1]];
    });

/// How long the full player waits before asking again for a waveform the
/// server is still analysing.
final waveformPollIntervalProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 2),
);

/// How many times the full player asks for one waveform before it gives up
/// and keeps the plain seek bar. About two minutes at the default interval.
final waveformPollAttemptsProvider = Provider<int>((ref) => 60);

/// The waveform of one track on one server. While the server is analysing
/// the track it asks again, so the waveform replaces the seek bar as soon as
/// the peaks exist. Any failure to get one is [Waveform.unavailable], so the
/// player keeps its seek bar.
final trackWaveformProvider = FutureProvider.autoDispose
    .family<Waveform, ({Uri server, int trackId})>((ref, key) async {
      final repo = LibraryRepository(_apiFor(ref, key.server));
      final interval = ref.watch(waveformPollIntervalProvider);
      final attempts = ref.watch(waveformPollAttemptsProvider);

      var disposed = false;
      ref.onDispose(() => disposed = true);

      for (var asked = 1; ; asked++) {
        final Waveform w;
        try {
          w = await repo.waveform(key.trackId);
        } on Object {
          return Waveform.unavailable;
        }
        if (w.status != WaveformStatus.pending) return w;
        if (asked >= attempts || disposed) return w;
        await Future<void>.delayed(interval);
        if (disposed) return w;
      }
    });
