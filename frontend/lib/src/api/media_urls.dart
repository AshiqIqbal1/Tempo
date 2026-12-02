import 'package:frontend/src/api/server_url.dart';

/// Stream and artwork URLs for tracks on one server.
class MediaUrls {
  const MediaUrls(this.baseUrl);

  final Uri baseUrl;

  Uri stream(int trackId) => joinServerPath(baseUrl, '/tracks/$trackId/stream');

  Uri art(int trackId) => joinServerPath(baseUrl, '/tracks/$trackId/art');

  Uri thumbnail(int trackId) =>
      joinServerPath(baseUrl, '/tracks/$trackId/art/thumbnail');
}
