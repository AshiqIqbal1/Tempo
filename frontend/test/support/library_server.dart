import 'dart:async';

import 'package:http/http.dart' as http;

import 'screen_harness.dart';

/// A Tempo server stub for the Library and its list screens. It answers the
/// legacy routes the app calls, records every request, and can be made slow,
/// failing or large.
class LibraryServer {
  LibraryServer({this.tracks, this.albums = const [], this.artists = const []});

  /// The whole library, in id order. Null means forty tracks.
  List<Map<String, dynamic>>? tracks;
  List<Map<String, dynamic>> albums;
  List<Map<String, dynamic>> artists;
  List<Map<String, dynamic>> playlists = [];

  /// The smart playlists the v1 route lists (built-ins and the reader's own).
  /// Left null, the route is absent, as on a server that predates them.
  List<Map<String, dynamic>>? smartPlaylists;

  /// Every request fails, as if the server were unreachable.
  bool fail = false;

  /// Paths (for example `/albums`) that answer 500 until removed from the set.
  final Set<String> failingPaths = {};

  /// When set, `/albums` waits for this before it answers.
  Completer<void>? albumsGate;

  final List<Uri> requests = [];

  List<Map<String, dynamic>> get _all => tracks ?? manyTracks(40);

  Future<http.Response> call(http.Request req) async {
    requests.add(req.url);
    if (fail) throw http.ClientException('unreachable');
    if (failingPaths.contains(req.url.path)) {
      return http.Response('server error', 500);
    }
    switch (req.url.path) {
      case '/tracks/shuffle':
        return jsonResponse(_all);
      case '/tracks':
        final q = req.url.queryParameters;
        final limit = int.parse(q['limit'] ?? '20');
        final offset = int.parse(q['offset'] ?? '0');
        return jsonResponse(_all.skip(offset).take(limit).toList());
      case '/albums':
        final gate = albumsGate;
        if (gate != null) await gate.future;
        return jsonResponse(albums);
      case '/artists':
        return jsonResponse(artists);
      case '/artists/tracks':
        return jsonResponse(manyTracks(3));
      case '/playlists':
        return jsonResponse(playlists);
      case '/api/v1/playlists':
        final smart = smartPlaylists;
        if (smart == null) return http.Response('not found', 404);
        return jsonResponse({'items': smart, 'next': null});
    }
    return http.Response('not found', 404);
  }

  /// The requests for [path], in order.
  List<Uri> to(String path) => requests.where((u) => u.path == path).toList();

  /// The `limit` values sent to the shuffle route.
  Iterable<String> get shuffleLimits =>
      to('/tracks/shuffle').map((u) => u.queryParameters['limit']!);
}

/// [count] albums, each with a first track for its cover.
List<Map<String, dynamic>> libraryAlbums(int count, {int start = 1}) => [
  for (var i = start; i < start + count; i++)
    {
      'album': 'Album ${i.toString().padLeft(4, '0')}',
      'artist': 'Artist ${(i % 47) + 1}',
      'track_count': 8,
      'year': 2000 + (i % 25),
      'first_track_id': i,
    },
];

/// [count] artists, each with at least five tracks (the server's rule).
List<Map<String, dynamic>> libraryArtists(int count) => [
  for (var i = 1; i <= count; i++)
    {'artist': 'Artist $i', 'track_count': i + 4},
];
