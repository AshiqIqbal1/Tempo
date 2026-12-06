import 'package:http/http.dart' as http;
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/auth/session.dart';

/// The server wants a second factor before it will sign this account in.
class MfaChallenge {
  const MfaChallenge({required this.token, this.expiresAt});

  /// The opaque one-time token to send back with the code. It is not a
  /// session and is never stored.
  final String token;

  /// When the server stops accepting it, if it said. The server is the judge
  /// of expiry, not this phone's clock.
  final DateTime? expiresAt;
}

/// What a password check led to.
sealed class LoginResult {
  const LoginResult();
}

final class LoginSignedIn extends LoginResult {
  const LoginSignedIn(this.session);
  final Session session;
}

final class LoginNeedsCode extends LoginResult {
  const LoginNeedsCode(this.challenge);
  final MfaChallenge challenge;
}

/// Signing in, creating the first account, joining by invite and signing out,
/// against one server.
///
/// None of these calls sends a session token except [logout], which ends the
/// session it is given. A wrong password or code is thrown as an
/// [HttpStatusException] carrying the server's own message.
class AuthRepository {
  AuthRepository(this._http, this._server);

  /// The name the server lists this session under.
  static const deviceName = 'Tempo for Android';

  final http.Client _http;
  final Uri _server;

  ApiClient _api({String? token}) => ApiClient(
    httpClient: _http,
    baseUrl: _server,
    tokenReader: token == null ? null : () => token,
  );

  /// Checks the password. An account without two-step verification is signed
  /// in at once; one with it gets a [MfaChallenge] to answer with
  /// [loginWithCode] or [loginWithBackupCode].
  Future<LoginResult> login(String username, String password) async {
    try {
      return LoginSignedIn(
        await _session('/api/v1/login', {
          'username': username.trim(),
          'password': password,
        }),
      );
    } on HttpStatusException catch (e) {
      // A server that asks for a code but sent no challenge to answer it with
      // (it is not one this app can sign in to) falls through as the error,
      // whose message tells the person what to do.
      final token = e.mfaToken;
      if (e.statusCode == 401 && e.code == 'mfa_required' && token != null) {
        return LoginNeedsCode(
          MfaChallenge(token: token, expiresAt: e.mfaExpiresAt),
        );
      }
      rethrow;
    }
  }

  /// Answers [challenge] with the current code from an authenticator app.
  /// Spaces and hyphens, as in a pasted `123 456`, are dropped; the code is
  /// sent as a string so a leading zero survives.
  Future<Session> loginWithCode(MfaChallenge challenge, String code) =>
      _session('/api/v1/login/mfa', {
        'mfa_token': challenge.token,
        'code': code.replaceAll(RegExp(r'[\s-]'), ''),
      });

  /// Answers [challenge] with one of the single-use backup codes. The server
  /// forgives case and dashes, so the text goes as typed apart from its edges.
  Future<Session> loginWithBackupCode(MfaChallenge challenge, String code) =>
      _session('/api/v1/login/mfa', {
        'mfa_token': challenge.token,
        'backup_code': code.trim(),
      });

  /// Creates the first admin with the one-time setup code the server printed
  /// at startup, and signs in as them.
  Future<Session> setup({
    required String code,
    required String username,
    required String password,
  }) => _session('/api/v1/setup', {
    'code': code.trim(),
    'username': username.trim(),
    'password': password,
  });

  /// Creates an account from an invite code and signs in as it.
  Future<Session> register({
    required String inviteCode,
    required String username,
    required String password,
  }) => _session('/api/v1/register', {
    'invite_code': inviteCode.trim(),
    'username': username.trim(),
    'password': password,
  });

  /// Ends the session that [token] belongs to on the server.
  Future<void> logout(String token) async {
    await _api(token: token).postJson('/api/v1/logout');
  }

  Future<Session> _session(String path, Map<String, Object?> body) async {
    final reply = await _api().postJson(path, {
      ...body,
      'device_name': deviceName,
    });
    if (reply case {
      'token': final String token,
      'user':
          {'username': final String username, 'role': final String role} &&
          final Map<String, Object?> user,
    } when token.isNotEmpty) {
      return Session(
        token: token,
        username: username,
        role: role,
        enrollmentRequired: user['mfa_enrollment_required'] == true,
      );
    }
    throw const BadResponseException();
  }
}
