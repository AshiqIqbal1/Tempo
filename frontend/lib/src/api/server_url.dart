/// Thrown by [normalizeServerUrl] when the input cannot be a server address.
class InvalidServerUrl implements Exception {
  const InvalidServerUrl([
    this.message =
        'Enter a server address like 192.168.1.10:8081 or https://music.example.com',
  ]);

  final String message;

  @override
  String toString() => message;
}

final _hostLabel = RegExp(r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$');

/// Turns what the user typed into a server base URL.
///
/// Trims spaces, adds `http://` when no scheme is given, lowercases the
/// scheme and host, and drops trailing slashes. Only http and https are
/// accepted, with a valid host name, IPv4 or bracketed IPv6 address and an
/// optional port. Credentials, queries and fragments are rejected.
Uri normalizeServerUrl(String input) {
  var text = input.trim();
  if (text.isEmpty) throw const InvalidServerUrl();
  if (!text.contains('://')) text = 'http://$text';

  final Uri parsed;
  try {
    parsed = Uri.parse(text);
  } on FormatException {
    throw const InvalidServerUrl();
  }

  if (parsed.scheme != 'http' && parsed.scheme != 'https') {
    throw const InvalidServerUrl();
  }
  if (!_isValidHost(parsed.host)) throw const InvalidServerUrl();
  if (parsed.hasPort && (parsed.port < 1 || parsed.port > 65535)) {
    throw const InvalidServerUrl();
  }
  if (parsed.userInfo.isNotEmpty || parsed.hasQuery || parsed.hasFragment) {
    throw const InvalidServerUrl();
  }

  var path = parsed.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }

  return Uri(
    scheme: parsed.scheme,
    host: parsed.host,
    port: parsed.hasPort ? parsed.port : null,
    path: path,
  );
}

bool _isValidHost(String host) {
  if (host.isEmpty) return false;
  // Uri.parse has already validated a bracketed IPv6 literal.
  if (host.contains(':')) return true;
  if (host.length > 253) return false;
  return host.split('.').every(_hostLabel.hasMatch);
}

/// Appends [path] (starting with `/`) to [base], keeping any base sub-path.
Uri joinServerPath(Uri base, String path, [Map<String, String>? query]) {
  return base.replace(
    path: '${base.path}$path',
    queryParameters: query == null || query.isEmpty ? null : query,
  );
}
