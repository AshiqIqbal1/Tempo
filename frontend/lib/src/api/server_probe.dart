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
  const ServerReachable(this.url);

  /// The address to save: the one checked, or the https or port it
  /// redirects to on the same host.
  final Uri url;

  @override
  String describe(Uri _) => 'Connected to $url';
}

/// The server redirects to another address, which the user should enter.
final class ServerRedirected extends ServerCheckResult {
  const ServerRedirected(this.from, this.to);

  final Uri from;
  final Uri to;

  @override
  String describe(Uri _) =>
      'The server at $from redirects to $to. Enter that address instead.';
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
///
/// Redirects are not followed. A redirect to https or another port on the
/// same host is checked once and that address is saved instead; a redirect
/// to another host is reported so the user can enter it.
class ServerProbe {
  ServerProbe(this._http, {this.timeout = defaultTimeout});

  static const defaultTimeout = Duration(seconds: 10);

  final http.Client _http;
  final Duration timeout;

  Future<ServerCheckResult> check(Uri baseUrl) => _check(
    baseUrl,
    upgrade: true,
  ).timeout(timeout, onTimeout: () => const ServerUnreachable());

  Future<ServerCheckResult> _check(Uri baseUrl, {required bool upgrade}) async {
    final api = ApiClient(
      httpClient: _http,
      baseUrl: baseUrl,
      requestTimeout: timeout,
      followRedirects: false,
    );

    try {
      if (_json(await api.get('/health')) case {'status': 'ok'}) {
        return ServerReachable(baseUrl);
      }
    } on FormatException {
      // Not JSON, so another service; fall back to the check below.
    } on HttpStatusException catch (e) {
      if (_movedTo(baseUrl, '/health', e.location) case final to?) {
        return _moved(baseUrl, to, upgrade: upgrade);
      }
    } on ApiException {
      return const ServerUnreachable();
    }

    try {
      final body = _json(await api.get('/playlists'));
      if (body == null || body is List) return ServerReachable(baseUrl);
      return const ServerNotTempo();
    } on FormatException {
      return const ServerNotTempo();
    } on HttpStatusException catch (e) {
      if (_movedTo(baseUrl, '/playlists', e.location) case final to?) {
        return _moved(baseUrl, to, upgrade: upgrade);
      }
      return ServerNotTempo(e.statusCode);
    } on ApiException {
      return const ServerUnreachable();
    }
  }

  Future<ServerCheckResult> _moved(
    Uri from,
    Uri to, {
    required bool upgrade,
  }) async {
    if (upgrade && to.host == from.host && to.path == from.path) {
      return _check(to, upgrade: false);
    }
    return ServerRedirected(from, to);
  }

  /// The server address a redirect of [path] to [location] points at, or
  /// null when it does not move the whole server (a login page, for example).
  static Uri? _movedTo(Uri baseUrl, String path, Uri? location) {
    if (location == null ||
        !(location.isScheme('http') || location.isScheme('https')) ||
        !location.path.endsWith(path)) {
      return null;
    }
    final to = Uri(
      scheme: location.scheme,
      host: location.host,
      port: location.hasPort ? location.port : null,
      path: location.path.substring(0, location.path.length - path.length),
    );
    return to == baseUrl ? null : to;
  }

  /// The body as JSON. Throws [FormatException] for anything else,
  /// including an empty body.
  static Object? _json(http.Response response) =>
      jsonDecode(utf8.decode(response.bodyBytes));
}
