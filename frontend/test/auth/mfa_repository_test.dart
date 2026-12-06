import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/auth/mfa_ports.dart';
import 'package:tempo/src/auth/mfa_repository.dart';
import 'package:url_launcher/url_launcher.dart';

final _server = Uri.parse('http://tempo.test:8081');

http.Response _json(Object? body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);

http.Response _error(
  int status,
  String code,
  String message, {
  Map<String, String> headers = const {},
}) => http.Response(
  jsonEncode({
    'error': {'code': code, 'message': message},
  }),
  status,
  headers: headers,
);

const _codes = ['AAAA-1111', 'BBBB-2222'];

void main() {
  late List<http.Request> sent;
  late http.Response Function(http.Request) answer;
  late MfaRepository repo;

  setUp(() {
    sent = [];
    answer = (_) => _json({});
    repo = MfaRepository(
      ApiClient(
        httpClient: MockClient((request) async {
          sent.add(request);
          return answer(request);
        }),
        baseUrl: _server,
        tokenReader: () => 'tok',
      ),
    );
  });

  Map<String, dynamic> body(int i) =>
      jsonDecode(sent[i].body) as Map<String, dynamic>;

  group('status', () {
    test('reads an account with two-step verification on', () async {
      answer = (_) => _json({
        'enabled': true,
        'enabled_at': '2026-12-01T10:30:00Z',
        'backup_codes_remaining': 7,
      });
      final status = await repo.status();
      expect(sent.single.method, 'GET');
      expect(sent.single.url.path, '/api/v1/me/mfa');
      expect(sent.single.headers['authorization'], 'Bearer tok');
      expect(status.enabled, isTrue);
      expect(status.backupCodesRemaining, 7);
      expect(status.enabledAt!.toUtc(), DateTime.utc(2026, 12, 1, 10, 30));
    });

    test('reads an account with it off', () async {
      answer = (_) => _json({
        'enabled': false,
        'enabled_at': null,
        'backup_codes_remaining': 0,
      });
      final status = await repo.status();
      expect(status.enabled, isFalse);
      expect(status.enabledAt, isNull);
    });

    test('reads whether the server requires enrollment', () async {
      answer = (_) => _json({
        'enabled': false,
        'enabled_at': null,
        'backup_codes_remaining': 0,
        'required': true,
        'enrollment_required': true,
      });
      final status = await repo.status();
      expect(status.enrollmentRequired, isTrue);
      answer = (_) => _json({
        'enabled': false,
        'backup_codes_remaining': 0,
        'required': false,
        'enrollment_required': false,
      });
      expect((await repo.status()).enrollmentRequired, isFalse);
    });

    test('a server that does not say leaves enrollment unknown', () async {
      answer = (_) => _json({'enabled': false, 'backup_codes_remaining': 0});
      expect((await repo.status()).enrollmentRequired, isNull);
    });

    test('an answer without the flag is not understood', () async {
      answer = (_) => _json({'backup_codes_remaining': 3});
      expect(repo.status(), throwsA(isA<BadResponseException>()));
    });

    test('a negative or odd count reads as none', () async {
      answer = (_) => _json({'enabled': true, 'backup_codes_remaining': -4});
      expect((await repo.status()).backupCodesRemaining, 0);
    });
  });

  group('enrolling', () {
    test('sends the password and returns the key and its link', () async {
      answer = (_) => _json({
        'secret': 'ABCDEFGHIJKLMNOP',
        'uri': 'otpauth://totp/Tempo:sam?secret=ABCDEFGHIJKLMNOP',
        'expires_at': '2026-12-06T10:15:00Z',
      });
      final e = await repo.startEnrollment('hunter2');
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/api/v1/me/mfa/enroll');
      expect(body(0), {'password': 'hunter2'});
      expect(e.secret, 'ABCDEFGHIJKLMNOP');
      expect(e.uri, startsWith('otpauth://totp/'));
    });

    test('a key that carries no link is not understood', () async {
      answer = (_) => _json({'secret': 'ABCD'});
      expect(repo.startEnrollment('pw'), throwsA(isA<BadResponseException>()));
    });

    test('the key never shows in the text of the object', () {
      const e = MfaEnrollment(
        secret: 'ABCDEFGHIJKLMNOP',
        uri: 'otpauth://totp/Tempo:sam?secret=ABCDEFGHIJKLMNOP',
      );
      expect('$e', isNot(contains('ABCDEFGH')));
      expect('$e', isNot(contains('otpauth')));
    });

    test('confirming sends the digits only, as a string', () async {
      answer = (_) => _json({'backup_codes': _codes});
      final codes = await repo.confirmEnrollment(' 012 345 ');
      expect(sent.single.url.path, '/api/v1/me/mfa/enroll/confirm');
      expect(body(0), {'code': '012345'});
      expect(codes, _codes);
    });

    test('hyphens of a pasted code are dropped too', () async {
      answer = (_) => _json({'backup_codes': _codes});
      await repo.confirmEnrollment('123-456');
      expect(body(0), {'code': '123456'});
    });

    test('backup codes that are not strings are not understood', () async {
      answer = (_) => _json({
        'backup_codes': ['ok', 5],
      });
      expect(
        repo.confirmEnrollment('123456'),
        throwsA(isA<BadResponseException>()),
      );
    });

    test('an empty list of backup codes is not understood', () async {
      answer = (_) => _json({'backup_codes': <String>[]});
      expect(
        repo.confirmEnrollment('123456'),
        throwsA(isA<BadResponseException>()),
      );
    });
  });

  group('managing', () {
    test('new backup codes need the password and a code', () async {
      answer = (_) => _json({'backup_codes': _codes});
      final codes = await repo.regenerateBackupCodes(
        password: 'pw',
        code: ' ab12-cd34 ',
      );
      expect(sent.single.url.path, '/api/v1/me/mfa/backup-codes');
      expect(body(0), {'password': 'pw', 'code': 'ab12-cd34'});
      expect(codes, _codes);
    });

    test(
      'turning it off posts the password and a code and expects 204',
      () async {
        answer = (_) => http.Response('', 204);
        await repo.disable(password: 'pw', code: '123456');
        expect(sent.single.method, 'POST');
        expect(sent.single.url.path, '/api/v1/me/mfa/disable');
        expect(body(0), {'password': 'pw', 'code': '123456'});
      },
    );
  });

  group('failures keep what the server said', () {
    test('a wrong code carries its code and message', () async {
      answer = (_) => _error(401, 'invalid_code', 'That code is not right.');
      await expectLater(
        repo.confirmEnrollment('000000'),
        throwsA(
          isA<HttpStatusException>()
              .having((e) => e.code, 'code', 'invalid_code')
              .having((e) => e.message, 'message', 'That code is not right.'),
        ),
      );
    });

    test('a lockout carries Retry-After', () async {
      answer = (_) => _error(
        429,
        'mfa_locked',
        'Too many wrong codes.',
        headers: {'retry-after': '900'},
      );
      await expectLater(
        repo.disable(password: 'pw', code: '123456'),
        throwsA(
          isA<HttpStatusException>()
              .having((e) => e.code, 'code', 'mfa_locked')
              .having((e) => e.retryAfter, 'retryAfter', Duration(minutes: 15)),
        ),
      );
    });

    test('an unreachable server is a NetworkException', () async {
      answer = (_) => throw http.ClientException('refused');
      await expectLater(repo.status(), throwsA(isA<NetworkException>()));
    });
  });

  group('the authenticator launcher', () {
    test('opens the link and says so', () async {
      Uri? asked;
      final launcher = UrlAuthenticatorLauncher((
        url, {
        mode = LaunchMode.platformDefault,
      }) async {
        asked = url;
        return true;
      });
      expect(
        await launcher.open('otpauth://totp/Tempo:sam?secret=ABCD'),
        isTrue,
      );
      expect(asked!.scheme, 'otpauth');
    });

    test('asks for an external application', () async {
      LaunchMode? seen;
      final launcher = UrlAuthenticatorLauncher((
        url, {
        mode = LaunchMode.platformDefault,
      }) async {
        seen = mode;
        return true;
      });
      await launcher.open('otpauth://totp/Tempo:sam?secret=ABCD');
      expect(seen, LaunchMode.externalApplication);
    });

    test('no app to take it is false, not an error', () async {
      final launcher = UrlAuthenticatorLauncher(
        (url, {mode = LaunchMode.platformDefault}) async => false,
      );
      expect(
        await launcher.open('otpauth://totp/Tempo:sam?secret=ABCD'),
        isFalse,
      );
    });

    test(
      'a launch that throws is false, and says nothing of the link',
      () async {
        final launcher = UrlAuthenticatorLauncher(
          (url, {mode = LaunchMode.platformDefault}) async =>
              throw PlatformException(
                code: 'ACTIVITY_NOT_FOUND',
                message: '$url',
              ),
        );
        expect(
          await launcher.open('otpauth://totp/Tempo:sam?secret=ABCD'),
          isFalse,
        );
      },
    );

    test('a link that is not a link is false', () async {
      final launcher = UrlAuthenticatorLauncher(
        (url, {mode = LaunchMode.platformDefault}) async => true,
      );
      expect(await launcher.open('http://[bad'), isFalse);
    });
  });
}
