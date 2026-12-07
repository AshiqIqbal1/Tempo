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
/// token and answered `401 session_expired` calls [onSessionExpired] once,
/// with the token it carried, and throws [SessionExpiredException].
class ApiClient {
  ApiClient({
    required http.Client httpClient,
    required this.baseUrl,
    this.requestTimeout = defaultRequestTimeout,
    this.followRedirects = true,
    this.tokenReader,
    this.onSessionExpired,
    this.onEnrollmentRequired,
  }) : _http = httpClient;

  static const connectTimeout = Duration(seconds: 10);
  static const defaultRequestTimeout = Duration(seconds: 30);

  /// How long an open stream may stay silent. The server's own limit for a
  /// reply is three minutes, so this only catches a connection that died.
  static const defaultStreamIdleTimeout = Duration(seconds: 60);

  final http.Client _http;
  final Uri baseUrl;

  /// Limit for a whole request, from sending to reading the last byte.
  final Duration requestTimeout;

  /// Whether GET redirects are followed. When false, a redirect fails with an
  /// [HttpStatusException] that carries its location.
  final bool followRedirects;

  /// The session token for the next request, or null for none.
  final String? Function()? tokenReader;

  /// Called with the token a request carried when the server rejects it as
  /// expired.
  final void Function(String token)? onSessionExpired;

  /// Called when a request sent with a token is answered `403
  /// mfa_enrollment_required`, with that token: the server requires this
  /// admin to set up two-step verification before anything else. The error is
  /// still thrown.
  final void Function(String token)? onEnrollmentRequired;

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

  /// PUTs [body] as JSON and returns the decoded response, if any.
  Future<Object?> putJson(String path, [Object? body]) async {
    final response = await _send('PUT', resolve(path), body: body);
    return _decode(response);
  }

  /// PATCHes [body] as JSON and returns the decoded response, if any.
  Future<Object?> patchJson(String path, [Object? body]) async {
    final response = await _send('PATCH', resolve(path), body: body);
    return _decode(response);
  }

  Future<void> delete(String path) async {
    await _send('DELETE', resolve(path));
  }

  /// POSTs [body] as JSON and returns the answer as a stream of bytes, for a
  /// reply that arrives in pieces (server-sent events).
  ///
  /// [requestTimeout] limits the wait for the server to start answering. After
  /// that the stream may run as long as it likes, but if nothing arrives for
  /// [idleTimeout] it fails with [ApiTimeoutException]. A non-2xx answer is
  /// thrown, with the server's code and `Retry-After`, before any stream
  /// exists. [ApiStream.cancel] drops the connection, so the server stops work
  /// for a reply nobody is waiting for.
  Future<ApiStream> postStream(
    String path,
    Object body, {
    Duration idleTimeout = defaultStreamIdleTimeout,
  }) async {
    final url = resolve(path);
    final abort = Completer<void>();
    final token = tokenReader?.call();
    final request = _request(
      'POST',
      url,
      abort,
      token,
      body: body,
      accept: 'text/event-stream',
    );
    final http.StreamedResponse response;
    try {
      response = await _guard(url, abort, () => _http.send(request));
    } on Object {
      if (!abort.isCompleted) abort.complete();
      rethrow;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final http.Response failed;
      try {
        failed = await _guard(
          url,
          abort,
          () => http.Response.fromStream(response),
        );
      } on Object {
        if (!abort.isCompleted) abort.complete();
        rethrow;
      }
      throw _statusError(url, token, failed);
    }
    return ApiStream._(response.stream, url, idleTimeout, () {
      if (!abort.isCompleted) abort.complete();
    });
  }

  Future<http.Response> _send(String method, Uri url, {Object? body}) async {
    final abort = Completer<void>();
    final token = tokenReader?.call();
    final request = _request(method, url, abort, token, body: body);
    final response = await _guard(
      url,
      abort,
      () => _http.send(request).then(http.Response.fromStream),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _statusError(url, token, response);
    }
    return response;
  }

  http.AbortableRequest _request(
    String method,
    Uri url,
    Completer<void> abort,
    String? token, {
    Object? body,
    String accept = 'application/json',
  }) {
    final request =
        http.AbortableRequest(method, url, abortTrigger: abort.future)
          ..followRedirects = followRedirects
          ..headers['accept'] = accept;
    if (token != null && token.isNotEmpty) {
      request.headers['authorization'] = 'Bearer $token';
    }
    if (body != null) {
      request
        ..headers['content-type'] = 'application/json; charset=utf-8'
        ..body = jsonEncode(body);
    }
    return request;
  }

  /// Runs [run] under [requestTimeout] and turns the ways a call can fail
  /// into [ApiException]s. A call that timed out is aborted.
  Future<T> _guard<T>(
    Uri url,
    Completer<void> abort,
    Future<T> Function() run,
  ) async {
    try {
      return await run().timeout(requestTimeout);
    } on TimeoutException {
      if (!abort.isCompleted) abort.complete();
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
  }

  /// The exception for a non-2xx [response].
  ApiException _statusError(Uri url, String? token, http.Response response) {
    if (token != null && _isSessionExpired(response)) {
      onSessionExpired?.call(token);
      return const SessionExpiredException();
    }
    final envelope = _envelope(response);
    if (token != null &&
        response.statusCode == 403 &&
        envelope.code == 'mfa_enrollment_required') {
      onEnrollmentRequired?.call(token);
    }
    return HttpStatusException(
      response.statusCode,
      envelope.message,
      _redirectLocation(url, response),
      envelope.code,
      _retryAfter(response),
      envelope.mfaToken,
      envelope.mfaExpiresAt,
    );
  }

  static Duration? _retryAfter(http.Response response) {
    final seconds = int.tryParse(response.headers['retry-after'] ?? '');
    return seconds == null || seconds < 0 ? null : Duration(seconds: seconds);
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

  /// The code and message of a `{"error": {"code": "...", "message": "..."}}`
  /// envelope, each null when the body does not carry it. A `401
  /// mfa_required` answer also carries its challenge beside the error, as
  /// `mfa_token` and `mfa_expires_at`; no other answer's siblings are read.
  ({String? code, String? message, String? mfaToken, DateTime? mfaExpiresAt})
  _envelope(http.Response response) {
    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body case {'error': final Map<String, dynamic> error}) {
        final message = error['message'];
        final code = error['code'];
        final isChallenge =
            response.statusCode == 401 && code == 'mfa_required';
        final token = isChallenge ? body['mfa_token'] : null;
        final expires = isChallenge ? body['mfa_expires_at'] : null;
        return (
          code: code is String && code.isNotEmpty ? code : null,
          message: message is String && message.trim().isNotEmpty
              ? message
              : null,
          mfaToken: token is String && token.isNotEmpty ? token : null,
          mfaExpiresAt: expires is String ? DateTime.tryParse(expires) : null,
        );
      }
    } on FormatException {
      // Plain-text error bodies carry no user-facing message.
    }
    return (code: null, message: null, mfaToken: null, mfaExpiresAt: null);
  }
}

/// The body of a streamed answer, and the way to stop it.
class ApiStream {
  ApiStream._(
    Stream<List<int>> source,
    this._url,
    this._idleTimeout,
    this._onCancel,
  ) {
    _out = StreamController<List<int>>(
      onCancel: () {
        _idle?.cancel();
        _onCancel();
        return _sub.cancel();
      },
    );
    _sub = source.listen(
      (chunk) {
        if (_out.isClosed) return;
        _arm();
        _out.add(chunk);
      },
      onError: (Object error, StackTrace stack) {
        _idle?.cancel();
        if (_out.isClosed) return;
        _out.addError(
          error is http.ClientException ||
                  error is SocketException ||
                  error is TlsException ||
                  error is HttpException
              ? NetworkException(_url, error)
              : error,
          stack,
        );
      },
      onDone: () {
        _idle?.cancel();
        if (!_out.isClosed) _out.close();
      },
    );
    _arm();
  }

  final void Function() _onCancel;
  final Duration _idleTimeout;
  final Uri _url;
  late final StreamController<List<int>> _out;
  late final StreamSubscription<List<int>> _sub;
  Timer? _idle;

  /// The bytes of the answer, ending when the server ends it or [cancel] runs.
  Stream<List<int>> get bytes => _out.stream;

  void _arm() {
    _idle?.cancel();
    _idle = Timer(_idleTimeout, () {
      if (_out.isClosed) return;
      _out.addError(ApiTimeoutException(_url));
      _onCancel();
      unawaited(_sub.cancel());
      unawaited(_out.close());
    });
  }

  /// Drops the connection and closes [bytes]. Safe to call more than once.
  void cancel() {
    _idle?.cancel();
    unawaited(_sub.cancel());
    _onCancel();
    if (!_out.isClosed) unawaited(_out.close());
  }
}
