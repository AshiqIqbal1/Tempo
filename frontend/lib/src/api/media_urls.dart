import 'package:frontend/src/api/server_url.dart';
import 'package:frontend/src/audio/stream_quality.dart';

/// Stream and artwork URLs for tracks on one server.
class MediaUrls {
  const MediaUrls(this.baseUrl);

  final Uri baseUrl;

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
}
