import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';

/// Whether two-step verification is on for the signed-in account. The server
/// never sends the secret or a code in this answer.
class MfaStatus {
  const MfaStatus({
    required this.enabled,
    this.enabledAt,
    this.backupCodesRemaining = 0,
    this.enrollmentRequired,
  });

  final bool enabled;
  final DateTime? enabledAt;
  final int backupCodesRemaining;

  /// Whether the server requires this account to set up two-step verification
  /// before using anything else. Null when the server did not say, which an
  /// older one does not.
  final bool? enrollmentRequired;
}

/// A new authenticator key, held in memory only while the person adds it to
/// their app. It is never saved, and [toString] hides it so a stray log line
/// or error report cannot carry it.
class MfaEnrollment {
  const MfaEnrollment({required this.secret, required this.uri});

  /// The key in base32, as the server sent it.
  final String secret;

  /// The `otpauth://` link that carries the same key.
  final String uri;

  @override
  String toString() => 'MfaEnrollment(hidden)';
}

/// The two-step verification calls of Settings: status, enrolling, new backup
/// codes and turning it off. Nothing here keeps a secret or a code after a
/// call returns, and nothing is logged.
///
/// Failures are thrown as the data layer's [ApiException]s, a wrong code or
/// password as an [HttpStatusException] with the server's own `code`,
/// message and `Retry-After`.
class MfaRepository {
  const MfaRepository(this._api);

  final ApiClient _api;

  Future<MfaStatus> status() async {
    final reply = await _api.getJson('/api/v1/me/mfa');
    if (reply case {'enabled': final bool enabled}) {
      final at = reply['enabled_at'];
      final left = reply['backup_codes_remaining'];
      final required = reply['enrollment_required'];
      return MfaStatus(
        enrollmentRequired: required is bool ? required : null,
        enabled: enabled,
        enabledAt: at is String ? DateTime.tryParse(at)?.toLocal() : null,
        backupCodesRemaining: left is int && left > 0 ? left : 0,
      );
    }
    throw const BadResponseException();
  }

  /// Checks [password] and asks for a new key. Nothing is turned on until
  /// [confirmEnrollment] succeeds.
  Future<MfaEnrollment> startEnrollment(String password) async {
    final reply = await _api.postJson('/api/v1/me/mfa/enroll', {
      'password': password,
    });
    if (reply case {
      'secret': final String secret,
      'uri': final String uri,
    } when secret.isNotEmpty && uri.isNotEmpty) {
      return MfaEnrollment(secret: secret, uri: uri);
    }
    throw const BadResponseException();
  }

  /// Turns two-step verification on with a current code of the new key, and
  /// returns the backup codes. The server shows them once.
  Future<List<String>> confirmEnrollment(String code) async => _codes(
    await _api.postJson('/api/v1/me/mfa/enroll/confirm', {
      'code': _digits(code),
    }),
  );

  /// Replaces every backup code. [code] is a current code or a backup code.
  Future<List<String>> regenerateBackupCodes({
    required String password,
    required String code,
  }) async => _codes(
    await _api.postJson('/api/v1/me/mfa/backup-codes', {
      'password': password,
      'code': _asTyped(code),
    }),
  );

  /// Turns two-step verification off. [code] is a current code or a backup
  /// code.
  Future<void> disable({required String password, required String code}) async {
    await _api.postJson('/api/v1/me/mfa/disable', {
      'password': password,
      'code': _asTyped(code),
    });
  }

  /// The code of an authenticator app without the spaces or hyphens of a
  /// pasted `123 456`. A string, so a leading zero survives.
  static String _digits(String code) => code.replaceAll(RegExp(r'[\s-]'), '');

  /// What the person typed, minus its edges. The server accepts either kind of
  /// code here and forgives spaces, hyphens and case.
  static String _asTyped(String code) => code.trim();

  static List<String> _codes(Object? reply) {
    if (reply case {'backup_codes': final List<Object?> codes}) {
      final strings = codes.whereType<String>().toList();
      if (strings.isNotEmpty && strings.length == codes.length) return strings;
    }
    throw const BadResponseException();
  }
}
