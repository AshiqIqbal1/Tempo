import 'dart:async';

import 'package:frontend/src/api/api_client.dart';
import 'package:frontend/src/api/api_exception.dart';
import 'package:frontend/src/models/playlist.dart';
import 'package:http/http.dart' as http;

/// The outcome of checking whether a URL is a Tempo server.
sealed class ServerCheckResult {
  const ServerCheckResult();

  /// A message for the connect screen.
  String describe(Uri url);
}

final class ServerReachable extends ServerCheckResult {
  const ServerReachable();

  @override
  String describe(Uri url) => 'Connected to $url';
}

final class ServerUnreachable extends ServerCheckResult {
  const ServerUnreachable();

  @override
  String describe(Uri url) => 'Could not reach $url';
}

/// Something answered, but not as a Tempo server.
final class ServerNotTempo extends ServerCheckResult {
  const ServerNotTempo([this.statusCode]);

  final int? statusCode;

  @override
  String describe(Uri url) {
    final status = statusCode;
    if (status == null || status == 404) return 'No Tempo server found at $url';
    return 'The server at $url returned an error (HTTP $status)';
  }
}

/// Checks a candidate server URL before it is saved.
///
/// Asks `GET /health` first. Servers from before the health endpoint answer
/// 404 there, so any non-2xx falls back to `GET /playlists`, which every
/// Tempo server answers with a JSON list. The whole check, fallback
/// included, is capped at [timeout].
class ServerProbe {
  ServerProbe(this._http, {this.timeout = defaultTimeout});

  static const defaultTimeout = Duration(seconds: 10);

  final http.Client _http;
  final Duration timeout;

  Future<ServerCheckResult> check(Uri baseUrl) {
    final api = ApiClient(
      httpClient: _http,
      baseUrl: baseUrl,
      requestTimeout: timeout,
    );
    return _check(
      api,
    ).timeout(timeout, onTimeout: () => const ServerUnreachable());
  }

  Future<ServerCheckResult> _check(ApiClient api) async {
    try {
      final response = await api.get('/health');
      // A captive portal or other web server may answer any path with a
      // page; only a non-HTML answer counts as a health check.
      if (!_isHtml(response)) return const ServerReachable();
    } on HttpStatusException {
      // Fall back to the legacy check below.
    } on ApiException {
      return const ServerUnreachable();
    }

    try {
      await api.getList('/playlists', PlaylistModel.tryParse);
      return const ServerReachable();
    } on HttpStatusException catch (e) {
      return ServerNotTempo(e.statusCode);
    } on BadResponseException {
      return const ServerNotTempo();
    } on ApiException {
      return const ServerUnreachable();
    }
  }

  static bool _isHtml(http.Response response) =>
      (response.headers['content-type'] ?? '').toLowerCase().startsWith(
        'text/html',
      );
}
