import 'dart:async';
import 'dart:convert';

import 'package:frontend/src/api/api_client.dart';
import 'package:frontend/src/api/api_exception.dart';
import 'package:http/http.dart' as http;

/// The outcome of checking whether a URL is a Tempo server.
sealed class ServerCheckResult {
  const ServerCheckResult();

  /// A message for the connect screen, naming the address it is about.
  String describe();
}

final class ServerReachable extends ServerCheckResult {
  const ServerReachable(this.url);

  /// The address to save: the one checked, or the same address over https
  /// when it redirects there.
  final Uri url;

  @override
  String describe() => 'Connected to $url';
}

/// The server redirects to another address, which the user should enter.
final class ServerRedirected extends ServerCheckResult {
  const ServerRedirected(this.from, this.to);

  final Uri from;
  final Uri to;

  @override
  String describe() =>
      'The server at $from redirects to $to. Enter that address instead.';
}

final class ServerUnreachable extends ServerCheckResult {
  const ServerUnreachable(this.url);

  final Uri url;

  @override
  String describe() => 'Could not reach $url';
}

/// Something answered, but not as a Tempo server.
final class ServerNotTempo extends ServerCheckResult {
  const ServerNotTempo(this.url, [this.statusCode]);

  final Uri url;
  final int? statusCode;

  @override
  String describe() {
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
/// Redirects are not followed. A redirect from http to the same address
/// over https is checked and that address is saved instead; any other
/// redirect is reported so the user can enter it.
class ServerProbe {
  ServerProbe(this._http, {this.timeout = defaultTimeout});

  static const defaultTimeout = Duration(seconds: 10);

  final http.Client _http;
  final Duration timeout;

  Future<ServerCheckResult> check(Uri baseUrl) async {
    final clock = Stopwatch()..start();
    final result = await _checkWithin(baseUrl, timeout);
    if (result case ServerRedirected(
      :final from,
      :final to,
    ) when to.isScheme('https') && to.replace(scheme: 'http') == from) {
      return _checkWithin(to, timeout - clock.elapsed);
    }
    return result;
  }

  Future<ServerCheckResult> _checkWithin(Uri baseUrl, Duration limit) => _check(
    baseUrl,
  ).timeout(limit, onTimeout: () => ServerUnreachable(baseUrl));

  Future<ServerCheckResult> _check(Uri baseUrl) async {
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
        return ServerRedirected(baseUrl, to);
      }
    } on ApiException {
      return ServerUnreachable(baseUrl);
    }

    try {
      final body = _json(await api.get('/playlists'));
      if (body == null || body is List) return ServerReachable(baseUrl);
      return ServerNotTempo(baseUrl);
    } on FormatException {
      return ServerNotTempo(baseUrl);
    } on HttpStatusException catch (e) {
      if (_movedTo(baseUrl, '/playlists', e.location) case final to?) {
        return ServerRedirected(baseUrl, to);
      }
      return ServerNotTempo(baseUrl, e.statusCode);
    } on ApiException {
      return ServerUnreachable(baseUrl);
    }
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
