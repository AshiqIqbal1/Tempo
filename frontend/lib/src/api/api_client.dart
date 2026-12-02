import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:frontend/src/api/api_exception.dart';
import 'package:frontend/src/api/server_url.dart';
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
class ApiClient {
  ApiClient({
    required http.Client httpClient,
    required this.baseUrl,
    this.requestTimeout = defaultRequestTimeout,
  }) : _http = httpClient;

  static const connectTimeout = Duration(seconds: 10);
  static const defaultRequestTimeout = Duration(seconds: 30);

  final http.Client _http;
  final Uri baseUrl;

  /// Limit for a whole request, from sending to reading the last byte.
  final Duration requestTimeout;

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
  /// A `null` or empty body is an empty list, as is an `{"items": [...]}`
  /// envelope. Entries that are not objects, or that [parse] rejects by
  /// returning null, are skipped.
  Future<List<T>> getList<T>(
    String path,
    T? Function(Map<String, dynamic> json) parse, {
    Map<String, String>? query,
  }) async {
    final body = await getJson(path, query: query);
    final Object items = switch (body) {
      null => const <Object?>[],
      {'items': final Object? inner} => inner ?? const <Object?>[],
      _ => body,
    };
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
    final request = http.AbortableRequest(
      method,
      url,
      abortTrigger: abort.future,
    )..headers['accept'] = 'application/json';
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
      throw HttpStatusException(response.statusCode, _serverMessage(response));
    }
    return response;
  }

  Object? _decode(http.Response response) {
    if (response.bodyBytes.isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const BadResponseException();
    }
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
