import 'dart:async';
import 'dart:convert';

import 'package:frontend/src/api/api_client.dart';
import 'package:frontend/src/api/api_exception.dart';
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
/// Asks `GET /health` first and accepts only Tempo's `{"status": "ok"}`
/// answer. Anything else (servers from before the health endpoint answer
/// 404 there) falls back to `GET /playlists`, which every Tempo server
/// answers with a JSON list, or JSON `null` when it has none. The whole
/// check, fallback included, is capped at [timeout].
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
      if (_json(await api.get('/health')) case {'status': 'ok'}) {
        return const ServerReachable();
      }
    } on FormatException {
      // Not JSON, so another service; fall back to the check below.
    } on HttpStatusException {
      // Fall back to the check below.
    } on ApiException {
      return const ServerUnreachable();
    }

    try {
      final body = _json(await api.get('/playlists'));
      if (body == null || body is List) return const ServerReachable();
      return const ServerNotTempo();
    } on FormatException {
      return const ServerNotTempo();
    } on HttpStatusException catch (e) {
      return ServerNotTempo(e.statusCode);
    } on ApiException {
      return const ServerUnreachable();
    }
  }

  /// The body as JSON. Throws [FormatException] for anything else,
  /// including an empty body.
  static Object? _json(http.Response response) =>
      jsonDecode(utf8.decode(response.bodyBytes));
}
