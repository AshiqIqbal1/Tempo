import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/api/server_url.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// A dart:io client with the app's connect timeout. Idle connections are
/// kept alive, so repeated calls to the same server reuse one socket.
HttpClient createIoHttpClient() =>
    HttpClient()..connectionTimeout = ApiClient.connectTimeout;

/// The one HTTP client the app shares for every API call.
http.Client createHttpClient() => IOClient(createIoHttpClient());

/// Talks JSON to one Tempo server.
///
/// All calls go through the injected [http.Client], which is shared and owned
/// by the caller (this class never closes it). Failures are thrown as
/// [ApiException] subtypes.
///
/// When [tokenReader] gives a token, every request carries it as a bearer
/// token. The reader is asked for each request, so a sign in or sign out is
/// picked up by clients that already exist. A request that was sent with a
/// token and answered `401 session_expired` calls [onSessionExpired] once and
/// throws [SessionExpiredException].
class ApiClient {
  ApiClient({
    required http.Client httpClient,
    required this.baseUrl,
    this.requestTimeout = defaultRequestTimeout,
    this.followRedirects = true,
    this.tokenReader,
    this.onSessionExpired,
  }) : _http = httpClient;

  static const connectTimeout = Duration(seconds: 10);
  static const defaultRequestTimeout = Duration(seconds: 30);

  final http.Client _http;
  final Uri baseUrl;

  /// Limit for a whole request, from sending to reading the last byte.
  final Duration requestTimeout;

  /// Whether GET redirects are followed. When false, a redirect fails with an
  /// [HttpStatusException] that carries its location.
  final bool followRedirects;

  /// The session token for the next request, or null for none.
  final String? Function()? tokenReader;

  /// Called when the server rejects the session token as expired.
  final void Function()? onSessionExpired;

  Uri resolve(String path, [Map<String, String>? query]) =>
      joinServerPath(baseUrl, path, query);

  /// GETs [path] and returns the raw 2xx response, without decoding it.
  Future<http.Response> get(String path, {Map<String, String>? query}) =>
      _send('GET', resolve(path, query));

  /// GETs [path] and returns the decoded JSON body (null for an empty body).
  Future<Object?> getJson(String path, {Map<String, String>? query}) async {
    final response = await _send('GET', resolve(path, query));
    return _decode(response);
  }

  /// GETs a JSON list and parses each object with [parse].
  ///
  /// A `null` or empty body is an empty list. Entries that are not objects,
  /// or that [parse] rejects by returning null, are skipped.
  Future<List<T>> getList<T>(
    String path,
    T? Function(Map<String, dynamic> json) parse, {
    Map<String, String>? query,
  }) async {
    final body = await getJson(path, query: query);
    final items = body ?? const <Object?>[];
    if (items is! List) throw const BadResponseException();
    return [
      for (final item in items)
        if (item is Map<String, dynamic>) ?parse(item),
    ];
  }

  /// POSTs [body] as JSON and returns the decoded response, if any.
  Future<Object?> postJson(String path, [Object? body]) async {
    final response = await _send('POST', resolve(path), body: body);
    return _decode(response);
  }

  Future<void> delete(String path) async {
    await _send('DELETE', resolve(path));
  }

  Future<http.Response> _send(String method, Uri url, {Object? body}) async {
    final abort = Completer<void>();
    final token = tokenReader?.call();
    final request =
        http.AbortableRequest(method, url, abortTrigger: abort.future)
          ..followRedirects = followRedirects
          ..headers['accept'] = 'application/json';
    if (token != null && token.isNotEmpty) {
      request.headers['authorization'] = 'Bearer $token';
    }
    if (body != null) {
      request
        ..headers['content-type'] = 'application/json; charset=utf-8'
        ..body = jsonEncode(body);
    }

    final http.Response response;
    try {
      response = await _http
          .send(request)
          .then(http.Response.fromStream)
          .timeout(requestTimeout);
    } on TimeoutException {
      abort.complete();
      throw ApiTimeoutException(url);
    } on http.ClientException catch (e) {
      throw NetworkException(url, e);
    } on SocketException catch (e) {
      throw NetworkException(url, e);
    } on TlsException catch (e) {
      throw NetworkException(url, e);
    } on HttpException catch (e) {
      throw NetworkException(url, e);
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (token != null && _isSessionExpired(response)) {
        onSessionExpired?.call();
        throw const SessionExpiredException();
      }
      throw HttpStatusException(
        response.statusCode,
        _serverMessage(response),
        _redirectLocation(url, response),
      );
    }
    return response;
  }

  static Uri? _redirectLocation(Uri url, http.Response response) {
    final location = response.headers['location'];
    if (location == null || response.statusCode ~/ 100 != 3) return null;
    final target = Uri.tryParse(location);
    return target == null ? null : url.resolveUri(target);
  }

  Object? _decode(http.Response response) {
    if (response.bodyBytes.isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const BadResponseException();
    }
  }

  static bool _isSessionExpired(http.Response response) {
    if (response.statusCode != 401) return false;
    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body case {'error': {'code': 'session_expired'}}) {
        return true;
      }
    } on FormatException {
      // Not the JSON error envelope, so not the server's expiry answer.
    }
    return false;
  }

  /// The message from a `{"error": {"message": "..."}}` envelope, if any.
  String? _serverMessage(http.Response response) {
    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body case {
        'error': {'message': final String message},
      } when message.trim().isNotEmpty) {
        return message;
      }
    } on FormatException {
      // Plain-text error bodies carry no user-facing message.
    }
    return null;
  }
}
