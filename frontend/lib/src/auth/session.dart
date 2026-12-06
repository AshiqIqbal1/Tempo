/// Who is signed in on this phone, and the token that proves it.
class Session {
  const Session({
    required this.token,
    required this.username,
    required this.role,
    this.enrollmentRequired = false,
  });

  /// The opaque session token the server issued. It goes in the
  /// `Authorization` header and nowhere else: never in a URL or a log.
  final String token;
  final String username;

  /// `admin` or `user`, as the server names the roles.
  final String role;

  bool get isAdmin => role == 'admin';

  /// The server said, in the reply that made this session, that this account
  /// must set up two-step verification before it can use anything else. Only
  /// ever true for an admin, and only for the launch it was said in: it is not
  /// saved, because the server says it again on the first refused call.
  final bool enrollmentRequired;

  Map<String, Object?> toJson() => {
    'token': token,
    'username': username,
    'role': role,
  };

  factory Session.fromJson(Map<String, Object?> json) =>
      tryParse(json) ?? (throw const FormatException('Not a session'));

  /// The session in [json], or null when it has no token or no username.
  static Session? tryParse(Object? json) {
    if (json is! Map) return null;
    final token = json['token'];
    final username = json['username'];
    if (token is! String || token.isEmpty) return null;
    if (username is! String || username.isEmpty) return null;
    final role = json['role'];
    return Session(
      token: token,
      username: username,
      role: role is String && role.isNotEmpty ? role : 'user',
    );
  }
}
