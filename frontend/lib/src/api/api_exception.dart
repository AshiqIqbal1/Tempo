/// A failed call to the Tempo server, with a message fit to show the user.
sealed class ApiException implements Exception {
  const ApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The server could not be reached (refused, no route, DNS, TLS, dropped).
final class NetworkException extends ApiException {
  const NetworkException(this.url, [this.cause])
    : super('Could not reach the server');

  final Uri url;
  final Object? cause;
}

/// The server accepted the request but did not answer in time.
final class ApiTimeoutException extends ApiException {
  const ApiTimeoutException(this.url)
    : super('The server took too long to respond');

  final Uri url;
}

/// The server answered with a non-2xx status.
final class HttpStatusException extends ApiException {
  const HttpStatusException(
    this.statusCode, [
    String? serverMessage,
    this.location,
    this.code,
    this.retryAfter,
    this.mfaToken,
    this.mfaExpiresAt,
  ]) : super(
         serverMessage ?? 'The server returned an error (HTTP $statusCode)',
       );

  final int statusCode;

  /// Where a redirect (3xx) answer points, resolved against the request URL.
  final Uri? location;

  /// The `code` of the server's error envelope, such as `quota_exhausted`.
  final String? code;

  /// How long the server asked the client to wait (`Retry-After`), if it did.
  final Duration? retryAfter;

  /// The one-time challenge that a `401 mfa_required` answer carries next to
  /// its error: the opaque token to send with the code, and when it stops
  /// working. Null on every other answer.
  final String? mfaToken;
  final DateTime? mfaExpiresAt;
}

/// The server no longer accepts the session token (it expired, was signed
/// out elsewhere, or its user was removed). The app goes back to sign in.
final class SessionExpiredException extends ApiException {
  const SessionExpiredException() : super(sessionExpiredMessage);
}

/// What the sign in screen says after a session ends on its own.
const sessionExpiredMessage = 'Your session expired, please sign in again';

/// The server answered 2xx with a body the app does not understand.
final class BadResponseException extends ApiException {
  const BadResponseException()
    : super('The server sent an unexpected response');
}

/// The message to show for any error caught from the data layer.
String describeError(Object error) =>
    error is ApiException ? error.message : 'Something went wrong';
