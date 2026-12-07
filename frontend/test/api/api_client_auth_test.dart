import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';

final _server = Uri.parse('http://tempo.test:8081');

http.Response _error(int status, String code, String message) => http.Response(
  jsonEncode({
    'error': {'code': code, 'message': message},
  }),
  status,
  headers: {'content-type': 'application/json'},
);

void main() {
  late List<http.Request> sent;
  late http.Response Function(http.Request) answer;

  ApiClient client({
    String? Function()? token,
    void Function(String token)? onSessionExpired,
  }) => ApiClient(
    httpClient: MockClient((request) async {
      sent.add(request);
      return answer(request);
    }),
    baseUrl: _server,
    tokenReader: token,
    onSessionExpired: onSessionExpired,
  );

  setUp(() {
    sent = [];
    answer = (_) => http.Response('[]', 200);
  });

  group('the session token', () {
    test('goes on every kind of request as a bearer token', () async {
      final api = client(token: () => 'tok-1');
      await api.get('/a');
      await api.getJson('/b');
      await api.getList('/c', (j) => j);
      await api.postJson('/d', {'x': 1});
      await api.delete('/e');
      expect(sent, hasLength(5));
      for (final request in sent) {
        expect(request.headers['authorization'], 'Bearer tok-1');
      }
    });

    test('is left off when nobody is signed in', () async {
      await client(token: () => null).getJson('/a');
      await client().getJson('/b');
      for (final request in sent) {
        expect(request.headers.containsKey('authorization'), isFalse);
      }
    });

    test('is read again for each request', () async {
      String? token = 'first';
      final api = client(token: () => token);
      await api.getJson('/a');
      token = 'second';
      await api.getJson('/b');
      token = null;
      await api.getJson('/c');
      expect(sent[0].headers['authorization'], 'Bearer first');
      expect(sent[1].headers['authorization'], 'Bearer second');
      expect(sent[2].headers.containsKey('authorization'), isFalse);
    });
  });

  group('an expired session', () {
    setUp(() {
      answer = (_) => _error(
        401,
        'session_expired',
        'Your session has expired. Sign in again.',
      );
    });

    test('is reported once, with the token the request carried, and thrown '
        'as SessionExpiredException', () async {
      final reportedTokens = <String>[];
      final api = client(
        token: () => 'tok',
        onSessionExpired: reportedTokens.add,
      );
      await expectLater(
        api.getJson('/tracks'),
        throwsA(
          isA<SessionExpiredException>().having(
            (e) => e.message,
            'message',
            'Your session expired, please sign in again',
          ),
        ),
      );
      expect(reportedTokens, ['tok']);
    });

    test('is caught on POST and DELETE as well', () async {
      var reported = 0;
      final api = client(
        token: () => 'tok',
        onSessionExpired: (_) => reported++,
      );
      await expectLater(
        api.postJson('/playlists', {'name': 'x'}),
        throwsA(isA<SessionExpiredException>()),
      );
      await expectLater(
        api.delete('/playlists/1'),
        throwsA(isA<SessionExpiredException>()),
      );
      expect(reported, 2);
    });

    test('is not a sign-out when no token was sent', () async {
      var reported = 0;
      final api = client(onSessionExpired: (_) => reported++);
      await expectLater(
        api.getJson('/tracks'),
        throwsA(isA<HttpStatusException>()),
      );
      expect(reported, 0);
    });
  });

  group('other 401 answers', () {
    test(
      'a wrong password is an ordinary error with the server text',
      () async {
        answer = (_) =>
            _error(401, 'invalid_credentials', 'invalid username or password');
        var reported = 0;
        final api = client(
          token: () => 'tok',
          onSessionExpired: (_) => reported++,
        );
        await expectLater(
          api.postJson('/api/v1/login', {'username': 'a'}),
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
        expect(reported, 0);
      },
    );
  });
}
