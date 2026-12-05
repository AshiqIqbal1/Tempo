import 'package:http/http.dart' as http;
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/auth/session.dart';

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

  Future<Session> login(String username, String password) => _session(
    '/api/v1/login',
    {'username': username.trim(), 'password': password},
  );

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
      'user': {'username': final String username, 'role': final String role},
    } when token.isNotEmpty) {
      return Session(token: token, username: username, role: role);
    }
    throw const BadResponseException();
  }
}
