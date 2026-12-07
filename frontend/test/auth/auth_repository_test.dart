import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/auth/auth_repository.dart';
import 'package:tempo/src/auth/session.dart';

final _server = Uri.parse('http://tempo.test:8081');

Map<String, Object?> _sessionBody({
  String token = 'tok-new',
  String username = 'alice',
  String role = 'admin',
}) => {
  'token': token,
  'expires_at': '2027-01-04T00:00:00Z',
  'user': {
    'id': 1,
    'username': username,
    'role': role,
    'created_at': '2026-12-05T00:00:00Z',
    'disabled': false,
  },
};

http.Response _json(Object? body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

http.Response _error(int status, String code, String message) => _json({
  'error': {'code': code, 'message': message},
}, status);

Future<Session> _signedIn(Future<LoginResult> result) async {
  final r = await result;
  expect(r, isA<LoginSignedIn>());
  return (r as LoginSignedIn).session;
}

http.Response _mfaRequired({
  String? token = 'chal-1',
  String? expiresAt = '2099-01-01T00:05:00Z',
}) => _json({
  'error': {
    'code': 'mfa_required',
    'message':
        'This account uses two-step verification. Update the Tempo app to sign in.',
  },
  'mfa_token': ?token,
  'mfa_expires_at': ?expiresAt,
}, 401);

void main() {
  late List<http.Request> sent;
  late http.Response Function(http.Request) answer;
  late AuthRepository repo;

  Map<String, dynamic> bodyOf(http.Request r) =>
      jsonDecode(r.body) as Map<String, dynamic>;

  setUp(() {
    sent = [];
    answer = (_) => _json(_sessionBody());
    repo = AuthRepository(
      MockClient((request) async {
        sent.add(request);
        return answer(request);
      }),
      _server,
    );
  });

  group('login', () {
    test('posts the credentials and returns the session', () async {
      final session = await _signedIn(repo.login('alice', 's3cret-pass'));
      final request = sent.single;
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/login');
      expect(bodyOf(request), {
        'username': 'alice',
        'password': 's3cret-pass',
        'device_name': 'Tempo for Android',
      });
      expect(session.token, 'tok-new');
      expect(session.username, 'alice');
      expect(session.role, 'admin');
    });

    test('sends no bearer token', () async {
      await repo.login('alice', 's3cret-pass');
      expect(sent.single.headers.containsKey('authorization'), isFalse);
    });

    test('does not trim the password', () async {
      await repo.login('alice', '  spaced  ');
      expect(bodyOf(sent.single)['password'], '  spaced  ');
    });

    test('trims the username', () async {
      await repo.login('  alice ', 'pw');
      expect(bodyOf(sent.single)['username'], 'alice');
    });

    test('throws the server message for a wrong password', () async {
      answer = (_) =>
          _error(401, 'invalid_credentials', 'invalid username or password');
      await expectLater(
        repo.login('alice', 'wrong'),
        throwsA(
          isA<HttpStatusException>()
              .having((e) => e.statusCode, 'status', 401)
              .having(
                (e) => e.message,
                'message',
                'invalid username or password',
              ),
        ),
      );
    });

    test('throws the server message when rate limited', () async {
      answer = (_) => _error(
        429,
        'rate_limited',
        'Too many failed attempts. Try again in 30 seconds.',
      );
      await expectLater(
        repo.login('alice', 'wrong'),
        throwsA(
          isA<HttpStatusException>().having(
            (e) => e.message,
            'message',
            'Too many failed attempts. Try again in 30 seconds.',
          ),
        ),
      );
    });

    test('a reply without a token is a bad response', () async {
      answer = (_) => _json({
        'user': {'username': 'alice'},
      });
      await expectLater(
        repo.login('alice', 'pw'),
        throwsA(isA<BadResponseException>()),
      );
    });
  });

  group('first-run setup', () {
    test('posts the code with the new admin account', () async {
      answer = (_) => _json(_sessionBody(), 201);
      final session = await repo.setup(
        code: 'ABCDE-FGHJK',
        username: 'owner',
        password: 'a long password',
      );
      final request = sent.single;
      expect(request.url.path, '/api/v1/setup');
      expect(bodyOf(request), {
        'code': 'ABCDE-FGHJK',
        'username': 'owner',
        'password': 'a long password',
        'device_name': 'Tempo for Android',
      });
      expect(session.token, 'tok-new');
    });

    test('throws the server message for a wrong code', () async {
      answer = (_) => _error(
        403,
        'forbidden',
        'The setup code is missing or not valid. Find it in the server log.',
      );
      await expectLater(
        repo.setup(
          code: 'nope',
          username: 'owner',
          password: 'a long password',
        ),
        throwsA(
          isA<HttpStatusException>()
              .having((e) => e.statusCode, 'status', 403)
              .having((e) => e.message, 'message', contains('setup code')),
        ),
      );
    });
  });

  group('invite sign-up', () {
    test('posts the invite code with the new account', () async {
      answer = (_) => _json(_sessionBody(username: 'sam', role: 'user'), 201);
      final session = await repo.register(
        inviteCode: 'JOIN-1234',
        username: 'sam',
        password: 'another password',
      );
      final request = sent.single;
      expect(request.url.path, '/api/v1/register');
      expect(bodyOf(request), {
        'invite_code': 'JOIN-1234',
        'username': 'sam',
        'password': 'another password',
        'device_name': 'Tempo for Android',
      });
      expect(session.username, 'sam');
      expect(session.role, 'user');
    });

    test('throws the server message when the name is taken', () async {
      answer = (_) =>
          _error(409, 'conflict', 'That username is already taken.');
      await expectLater(
        repo.register(inviteCode: 'x', username: 'sam', password: 'pw12345678'),
        throwsA(
          isA<HttpStatusException>().having(
            (e) => e.message,
            'message',
            'That username is already taken.',
          ),
        ),
      );
    });
  });

  group('logout', () {
    test('ends the session it is given, with that token', () async {
      answer = (_) => http.Response('', 204);
      await repo.logout('tok-old');
      final request = sent.single;
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/logout');
      expect(request.headers['authorization'], 'Bearer tok-old');
    });
  });

  group('two-step sign in', () {
    test('an account without two-step gets a session as before', () async {
      final r = await repo.login('alice', 'pw');
      expect(r, isA<LoginSignedIn>());
    });

    test('mfa_required becomes a challenge, not an error', () async {
      answer = (_) => _mfaRequired();
      final r = await repo.login('alice', 'pw');
      expect(r, isA<LoginNeedsCode>());
      final challenge = (r as LoginNeedsCode).challenge;
      expect(challenge.token, 'chal-1');
      expect(challenge.expiresAt, DateTime.utc(2099, 1, 1, 0, 5));
    });

    test('a challenge with an unreadable expiry is still usable', () async {
      answer = (_) => _mfaRequired(expiresAt: 'soon');
      final r = await repo.login('alice', 'pw');
      expect((r as LoginNeedsCode).challenge.expiresAt, isNull);
    });

    test(
      'mfa_required without a challenge is shown as the server words it',
      () async {
        answer = (_) => _mfaRequired(token: null, expiresAt: null);
        await expectLater(
          repo.login('alice', 'pw'),
          throwsA(
            isA<HttpStatusException>()
                .having((e) => e.code, 'code', 'mfa_required')
                .having(
                  (e) => e.message,
                  'message',
                  contains('Update the Tempo'),
                ),
          ),
        );
      },
    );

    test('an empty challenge token is not a challenge', () async {
      answer = (_) => _mfaRequired(token: '');
      await expectLater(
        repo.login('alice', 'pw'),
        throwsA(isA<HttpStatusException>()),
      );
    });

    test(
      'a wrong password for an account with two-step is unchanged',
      () async {
        answer = (_) =>
            _error(401, 'invalid_credentials', 'invalid username or password');
        await expectLater(
          repo.login('alice', 'wrong'),
          throwsA(
            isA<HttpStatusException>().having(
              (e) => e.code,
              'code',
              'invalid_credentials',
            ),
          ),
        );
      },
    );

    test('posts the challenge and the code, with no bearer token', () async {
      answer = (_) => _json(_sessionBody(token: 'tok-mfa'));
      final session = await repo.loginWithCode(
        const MfaChallenge(token: 'chal-1'),
        '123456',
      );
      final request = sent.single;
      expect(request.method, 'POST');
      expect(request.url.path, '/api/v1/login/mfa');
      expect(request.headers.containsKey('authorization'), isFalse);
      expect(bodyOf(request), {
        'mfa_token': 'chal-1',
        'code': '123456',
        'device_name': 'Tempo for Android',
      });
      expect(session.token, 'tok-mfa');
    });

    test('keeps leading zeros and sends the code as a string', () async {
      await repo.loginWithCode(const MfaChallenge(token: 'c'), '012345');
      expect(bodyOf(sent.single)['code'], '012345');
    });

    test('strips spaces and hyphens from a pasted code', () async {
      await repo.loginWithCode(const MfaChallenge(token: 'c'), ' 123 456 ');
      await repo.loginWithCode(const MfaChallenge(token: 'c'), '123-456');
      expect(bodyOf(sent[0])['code'], '123456');
      expect(bodyOf(sent[1])['code'], '123456');
    });

    test('posts a backup code under its own field', () async {
      await repo.loginWithBackupCode(
        const MfaChallenge(token: 'chal-1'),
        ' ABCDE-FGHJK-MNPQR-STVWX ',
      );
      final body = bodyOf(sent.single);
      expect(sent.single.url.path, '/api/v1/login/mfa');
      expect(body['backup_code'], 'ABCDE-FGHJK-MNPQR-STVWX');
      expect(body.containsKey('code'), isFalse);
      expect(body['mfa_token'], 'chal-1');
    });

    test('a wrong code throws the server message and code', () async {
      answer = (_) => _error(401, 'invalid_code', 'That code is not right.');
      await expectLater(
        repo.loginWithCode(const MfaChallenge(token: 'c'), '000000'),
        throwsA(
          isA<HttpStatusException>()
              .having((e) => e.code, 'code', 'invalid_code')
              .having((e) => e.message, 'message', 'That code is not right.'),
        ),
      );
    });

    test('a lockout carries Retry-After', () async {
      answer = (_) => http.Response(
        jsonEncode({
          'error': {'code': 'mfa_locked', 'message': 'Too many wrong codes.'},
        }),
        429,
        headers: {'content-type': 'application/json', 'retry-after': '900'},
      );
      await expectLater(
        repo.loginWithCode(const MfaChallenge(token: 'c'), '000000'),
        throwsA(
          isA<HttpStatusException>()
              .having((e) => e.code, 'code', 'mfa_locked')
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(minutes: 15),
              ),
        ),
      );
    });

    test('a code reply without a token is a bad response', () async {
      answer = (_) => _json({'user': {}});
      await expectLater(
        repo.loginWithCode(const MfaChallenge(token: 'c'), '123456'),
        throwsA(isA<BadResponseException>()),
      );
    });

    test('mfa fields in a reply to the code step are not mistaken for a '
        'challenge', () async {
      answer = (_) => _mfaRequired();
      await expectLater(
        repo.loginWithCode(const MfaChallenge(token: 'c'), '123456'),
        throwsA(isA<HttpStatusException>()),
      );
    });
  });

  group('the enrollment flag', () {
    test('a sign-in reply whose user must enroll says so', () async {
      answer = (_) => _json({
        ..._sessionBody(),
        'user': {
          ...(_sessionBody()['user'] as Map<String, Object?>),
          'mfa_enrollment_required': true,
        },
      });
      final session = await _signedIn(repo.login('alice', 'pw'));
      expect(session.enrollmentRequired, isTrue);
    });

    test('without the key, or with false, it is not required', () async {
      answer = (_) => _json(_sessionBody());
      expect(
        (await _signedIn(repo.login('alice', 'pw'))).enrollmentRequired,
        isFalse,
      );
      answer = (_) => _json({
        ..._sessionBody(),
        'user': {
          ...(_sessionBody()['user'] as Map<String, Object?>),
          'mfa_enrollment_required': false,
        },
      });
      expect(
        (await _signedIn(repo.login('alice', 'pw'))).enrollmentRequired,
        isFalse,
      );
    });

    test('a code step reply carries it too', () async {
      answer = (_) => _json({
        ..._sessionBody(),
        'user': {
          ...(_sessionBody()['user'] as Map<String, Object?>),
          'mfa_enrollment_required': true,
        },
      });
      final session = await repo.loginWithCode(
        const MfaChallenge(token: 'c'),
        '123456',
      );
      expect(session.enrollmentRequired, isTrue);
    });

    test('it is not part of what is saved on the phone', () {
      const session = Session(
        token: 't',
        username: 'a',
        role: 'admin',
        enrollmentRequired: true,
      );
      expect(session.toJson().containsKey('enrollmentRequired'), isFalse);
      expect(Session.fromJson(session.toJson()).enrollmentRequired, isFalse);
    });
  });
}
