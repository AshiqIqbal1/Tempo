import 'package:tempo/src/api/server_url.dart';
import 'package:tempo/src/audio/stream_quality.dart';
import 'package:tempo/src/models/track.dart';

/// Stream and artwork URLs for tracks on one server.
///
/// The server wants the session on every media request. It travels in
/// [headers], never in a URL, where it would end up in proxy logs.
class MediaUrls {
  const MediaUrls(this.baseUrl, {this.token});

  final Uri baseUrl;

  /// The signed-in session token, or null while signed out.
  final String? token;

  /// The request headers that make a stream, cover or artwork request belong
  /// to the signed-in user. Empty without a token.
  Map<String, String> get headers {
    final t = token;
    return t == null || t.isEmpty ? const {} : {'Authorization': 'Bearer $t'};
  }

  /// The stream for [trackId] at [quality]. The server transcodes it when the
  /// quality is lower than the file, and older servers ignore the parameter
  /// and send the original.
  Uri stream(int trackId, {StreamQuality quality = StreamQuality.original}) =>
      joinServerPath(
        baseUrl,
        '/tracks/$trackId/stream',
      ).replace(queryParameters: {'quality': quality.apiValue});

  Uri art(int trackId) => joinServerPath(baseUrl, '/tracks/$trackId/art');

  Uri thumbnail(int trackId) =>
      joinServerPath(baseUrl, '/tracks/$trackId/art/thumbnail');

  /// The full cover of [track]. When the server named the cover with a hash
  /// the url is the hash's, so every track of an album shares one url, and so
  /// one entry in the image cache; otherwise it is the per-track route.
  Uri artFor(TrackModel track) =>
      _byHash(track.artHash, 'full') ?? art(track.id);

  /// The thumbnail of [track]'s cover, by hash when there is one (see
  /// [artFor]).
  Uri thumbnailFor(TrackModel track) =>
      _byHash(track.artHash, 'thumb') ?? thumbnail(track.id);

  Uri? _byHash(String? hash, String size) => hash == null
      ? null
      : joinServerPath(
          baseUrl,
          '/api/v1/art/$hash',
        ).replace(queryParameters: {'size': size});

  /// The photo of an artist, named by the hash the server sent in the artist
  /// list. The hash names the bytes, so the picture at a url never changes.
  Uri artistPhoto(String hash) =>
      joinServerPath(baseUrl, '/api/v1/artist-photos/$hash');
}
