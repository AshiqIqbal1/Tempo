import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tempo/src/auth/session.dart';

/// Where the signed-in session is kept between launches.
abstract interface class SessionStore {
  /// The saved session, or null when nobody is signed in.
  Future<Session?> read();

  Future<void> write(Session session);

  Future<void> clear();
}

/// Keeps the session in the platform's secure storage: encrypted with a key
/// held in the Android Keystore, so the token is not readable from plain
/// shared preferences or a copy of the app's data folder.
class SecureSessionStore implements SessionStore {
  const SecureSessionStore([this._storage = const FlutterSecureStorage()]);

  static const _key = 'session';

  final FlutterSecureStorage _storage;

  @override
  Future<Session?> read() async {
    final String? raw;
    try {
      raw = await _storage.read(key: _key);
    } on Object {
      // A keystore that cannot be opened reads as signed out: signing in
      // again is better than an app that fails on every launch.
      return null;
    }
    if (raw == null) return null;
    try {
      final session = Session.tryParse(jsonDecode(raw));
      if (session != null) return session;
    } on FormatException {
      // Falls through to dropping the value below.
    }
    await clear();
    return null;
  }

  @override
  Future<void> write(Session session) =>
      _storage.write(key: _key, value: jsonEncode(session.toJson()));

  @override
  Future<void> clear() async {
    try {
      await _storage.delete(key: _key);
    } on Object {
      // Nothing more can be done about a keystore that will not open.
    }
  }
}

/// Keeps the session in memory only. It is what the app uses until `main`
/// swaps in [SecureSessionStore], and what tests use.
class MemorySessionStore implements SessionStore {
  MemorySessionStore([this._session]);

  Session? _session;

  @override
  Future<Session?> read() async => _session;

  @override
  Future<void> write(Session session) async => _session = session;

  @override
  Future<void> clear() async => _session = null;
}
