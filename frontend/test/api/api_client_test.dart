import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/models/track.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/counting_client.dart';

final _base = Uri.parse('http://192.168.1.10:8081');

ApiClient _client(MockClientHandler handler, {Duration? timeout}) => ApiClient(
  httpClient: MockClient(handler),
  baseUrl: _base,
  requestTimeout: timeout ?? ApiClient.defaultRequestTimeout,
);

http.Response _json(Object? body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

void main() {
  group('timeouts', () {
    test('the dart:io client has a 10 s connect timeout', () {
      final io = createIoHttpClient();
      addTearDown(io.close);
      expect(io.connectionTimeout, const Duration(seconds: 10));
    });

    test(
      'a response slower than the request timeout fails with ApiTimeoutException',
      () async {
        final api = _client(
          (_) => Completer<http.Response>().future,
          timeout: const Duration(milliseconds: 50),
        );
        final watch = Stopwatch()..start();
        await expectLater(
          api.getJson('/tracks'),
          throwsA(isA<ApiTimeoutException>()),
        );
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      },
    );

    test('a slow real server fails with ApiTimeoutException', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        request.response.write('[]');
        await request.response.close();
      });
      final http.Client inner = createHttpClient();
      addTearDown(inner.close);
      final api = ApiClient(
        httpClient: inner,
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        requestTimeout: const Duration(milliseconds: 100),
      );
      await expectLater(
        api.getJson('/tracks'),
        throwsA(isA<ApiTimeoutException>()),
      );
    });
  });

  group('requests', () {
    test('GET resolves the path and query against the base URL', () async {
      late Uri seen;
      final api = _client((req) async {
        seen = req.url;
        return _json([]);
      });
      await api.getJson('/tracks/search', query: {'q': 'a b&c', 'limit': '30'});
      expect(seen.origin, 'http://192.168.1.10:8081');
      expect(seen.path, '/tracks/search');
      expect(seen.queryParameters, {'q': 'a b&c', 'limit': '30'});
    });

    test('a sub-path base URL is kept', () async {
      late Uri seen;
      final api = ApiClient(
        httpClient: MockClient((req) async {
          seen = req.url;
          return _json([]);
        }),
        baseUrl: Uri.parse('https://example.com/tempo'),
      );
      await api.getJson('/playlists');
      expect(seen.toString(), 'https://example.com/tempo/playlists');
    });

    test('POST sends a JSON body', () async {
      late http.Request seen;
      final api = _client((req) async {
        seen = req;
        return http.Response('', 204);
      });
      await api.postJson('/playlists/1/tracks', {'track_id': 5});
      expect(seen.method, 'POST');
      expect(seen.headers['content-type'], startsWith('application/json'));
      expect(jsonDecode(seen.body), {'track_id': 5});
    });

    test('PUT sends a JSON body and decodes the answer', () async {
      late http.Request seen;
      final api = _client((req) async {
        seen = req;
        return _json({'enabled': true});
      });
      final body = await api.putJson('/api/v1/artist-photos', {
        'enabled': true,
      });
      expect(seen.method, 'PUT');
      expect(seen.url.path, '/api/v1/artist-photos');
      expect(seen.headers['content-type'], startsWith('application/json'));
      expect(jsonDecode(seen.body), {'enabled': true});
      expect(body, {'enabled': true});
    });

    test('DELETE accepts 204 with no body', () async {
      final api = _client((req) async => http.Response('', 204));
      await api.delete('/playlists/1');
    });
  });

  group('JSON lists', () {
    test('decodes a list', () async {
      final api = _client(
        (_) async => _json([
          {'id': 1, 'title': 'A', 'artist': 'B', 'album': 'C', 'duration': 3.5},
        ]),
      );
      final tracks = await api.getList('/tracks', TrackModel.tryParse);
      expect(tracks.single.title, 'A');
    });

    test('JSON null is an empty list', () async {
      final api = _client((_) async => http.Response('null\n', 200));
      expect(
        await api.getList('/tracks/shuffle', TrackModel.tryParse),
        isEmpty,
      );
    });

    test('[] is an empty list', () async {
      final api = _client((_) async => _json([]));
      expect(
        await api.getList('/tracks/shuffle', TrackModel.tryParse),
        isEmpty,
      );
    });

    test('an empty body is an empty list', () async {
      final api = _client((_) async => http.Response('', 200));
      expect(
        await api.getList('/tracks/shuffle', TrackModel.tryParse),
        isEmpty,
      );
    });

    test('entries without an id or of the wrong shape are skipped', () async {
      final api = _client(
        (_) async => _json([
          {'title': 'no id'},
          'garbage',
          null,
          {'id': 2},
        ]),
      );
      final tracks = await api.getList('/tracks', TrackModel.tryParse);
      expect(tracks.map((t) => t.id), [2]);
    });

    test(
      'a JSON object where a list is expected is a BadResponseException',
      () async {
        final api = _client((_) async => _json({'unexpected': true}));
        await expectLater(
          api.getList('/tracks', TrackModel.tryParse),
          throwsA(isA<BadResponseException>()),
        );
      },
    );

    test('invalid JSON is a BadResponseException', () async {
      final api = _client((_) async => http.Response('<html>oops</html>', 200));
      await expectLater(
        api.getList('/tracks', TrackModel.tryParse),
        throwsA(isA<BadResponseException>()),
      );
    });
  });

  group('error mapping', () {
    test('ClientException becomes NetworkException', () async {
      final api = _client(
        (req) async => throw http.ClientException('refused', req.url),
      );
      await expectLater(
        api.getJson('/tracks'),
        throwsA(isA<NetworkException>()),
      );
    });

    test('SocketException becomes NetworkException', () async {
      final api = _client(
        (_) async => throw const SocketException('No route to host'),
      );
      await expectLater(
        api.getJson('/tracks'),
        throwsA(isA<NetworkException>()),
      );
    });

    test('a TLS handshake failure becomes NetworkException', () async {
      final api = _client(
        (_) async => throw const HandshakeException('bad cert'),
      );
      await expectLater(
        api.getJson('/tracks'),
        throwsA(isA<NetworkException>()),
      );
    });

    test('a real refused connection becomes NetworkException', () async {
      // Bind and close a port so nothing listens on it.
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      final http.Client inner = createHttpClient();
      addTearDown(inner.close);
      final api = ApiClient(
        httpClient: inner,
        baseUrl: Uri.parse('http://127.0.0.1:$port'),
      );
      await expectLater(
        api.getJson('/health'),
        throwsA(isA<NetworkException>()),
      );
    });

    test('a 500 with a plain-text body becomes HttpStatusException', () async {
      final api = _client((_) async => http.Response('failed\n', 500));
      await expectLater(
        api.getJson('/albums'),
        throwsA(
          isA<HttpStatusException>()
              .having((e) => e.statusCode, 'statusCode', 500)
              .having((e) => e.message, 'message', contains('500')),
        ),
      );
    });

    test('a 404 becomes HttpStatusException', () async {
      final api = _client(
        (_) async => http.Response('404 page not found', 404),
      );
      await expectLater(
        api.getJson('/nope'),
        throwsA(
          isA<HttpStatusException>().having(
            (e) => e.statusCode,
            'statusCode',
            404,
          ),
        ),
      );
    });

    test('the server error envelope message is used when present', () async {
      final api = _client(
        (_) async => _json({
          'error': {'code': 'not_found', 'message': 'Playlist not found'},
        }, 404),
      );
      await expectLater(
        api.getJson('/playlists/9/tracks'),
        throwsA(
          isA<HttpStatusException>().having(
            (e) => e.message,
            'message',
            'Playlist not found',
          ),
        ),
      );
    });

    test('every ApiException has a readable message', () {
      final errors = <ApiException>[
        NetworkException(_base),
        ApiTimeoutException(_base),
        HttpStatusException(503),
        BadResponseException(),
      ];
      for (final e in errors) {
        expect(e.message, isNotEmpty);
        expect(e.toString(), e.message);
      }
    });
  });

  group('client reuse', () {
    test(
      '20 sequential calls go through one injected client that is never closed',
      () async {
        final counting = CountingClient(MockClient((_) async => _json([])));
        final api = ApiClient(httpClient: counting, baseUrl: _base);
        for (var i = 0; i < 20; i++) {
          await api.getList('/tracks/shuffle', TrackModel.tryParse);
        }
        expect(counting.sent, hasLength(20));
        expect(counting.closeCount, 0);
      },
    );

    test(
      '20 sequential calls to a real server reuse one TCP connection',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final remotePorts = <int>{};
        server.listen((request) async {
          remotePorts.add(request.connectionInfo!.remotePort);
          request.response.headers.contentType = ContentType.json;
          request.response.write('[]');
          await request.response.close();
        });
        final http.Client inner = createHttpClient();
        addTearDown(inner.close);
        final api = ApiClient(
          httpClient: inner,
          baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
        );
        for (var i = 0; i < 20; i++) {
          await api.getList('/tracks/shuffle', TrackModel.tryParse);
        }
        expect(remotePorts, hasLength(1));
      },
    );
  });

  group('the mfa challenge in an error body', () {
    Future<HttpStatusException> failWith(http.Response r) async {
      final api = _client((_) async => r);
      try {
        await api.postJson('/api/v1/login', {});
      } on HttpStatusException catch (e) {
        return e;
      }
      throw StateError('did not throw');
    }

    test('a 401 mfa_required carries its token and expiry', () async {
      final e = await failWith(
        _json({
          'error': {'code': 'mfa_required', 'message': 'Two-step needed'},
          'mfa_token': 'chal-9',
          'mfa_expires_at': '2099-01-01T00:05:00Z',
        }, 401),
      );
      expect(e.statusCode, 401);
      expect(e.code, 'mfa_required');
      expect(e.message, 'Two-step needed');
      expect(e.mfaToken, 'chal-9');
      expect(e.mfaExpiresAt, DateTime.utc(2099, 1, 1, 0, 5));
    });

    test('an unreadable expiry is dropped, the token kept', () async {
      final e = await failWith(
        _json({
          'error': {'code': 'mfa_required', 'message': 'm'},
          'mfa_token': 'chal-9',
          'mfa_expires_at': 'never',
        }, 401),
      );
      expect(e.mfaToken, 'chal-9');
      expect(e.mfaExpiresAt, isNull);
    });

    test('a non-string token is ignored', () async {
      final e = await failWith(
        _json({
          'error': {'code': 'mfa_required', 'message': 'm'},
          'mfa_token': 12345,
        }, 401),
      );
      expect(e.mfaToken, isNull);
    });

    test(
      'other errors never carry a challenge, even with the fields',
      () async {
        final e = await failWith(
          _json({
            'error': {'code': 'invalid_code', 'message': 'no'},
            'mfa_token': 'sneaky',
          }, 401),
        );
        expect(e.mfaToken, isNull);
        expect(e.code, 'invalid_code');
      },
    );

    test('unknown sibling fields are still ignored', () async {
      final e = await failWith(
        _json({
          'error': {'code': 'quota_exhausted', 'message': 'm'},
          'extra': {'a': 1},
        }, 429),
      );
      expect(e.code, 'quota_exhausted');
      expect(e.mfaToken, isNull);
    });
  });

  group('mfa_enrollment_required', () {
    http.Response err(int status, String code, String message) => _json({
      'error': {'code': code, 'message': message},
    }, status);

    Future<(Object?, List<String>)> call(
      http.Response reply, {
      String? token = 'tok',
    }) async {
      final fired = <String>[];
      final client = ApiClient(
        httpClient: MockClient((_) async => reply),
        baseUrl: _base,
        tokenReader: () => token,
        onEnrollmentRequired: (_) => fired.add('x'),
      );
      Object? error;
      try {
        await client.getJson('/api/v1/tracks/shuffle');
      } on Object catch (e) {
        error = e;
      }
      return (error, fired);
    }

    test('a 403 with that code tells the app, and is still thrown', () async {
      final (error, fired) = await call(
        err(403, 'mfa_enrollment_required', 'Set it up to continue.'),
      );
      expect(fired, hasLength(1));
      expect(error, isA<HttpStatusException>());
      expect((error as HttpStatusException).code, 'mfa_enrollment_required');
      expect(error.statusCode, 403);
    });

    test('other 403 answers do not', () async {
      final (_, fired) = await call(err(403, 'forbidden', 'No.'));
      expect(fired, isEmpty);
      final (_, firedPolicy) = await call(
        err(403, 'mfa_required_by_policy', 'No.'),
      );
      expect(firedPolicy, isEmpty);
    });

    test('the code on another status does not', () async {
      final (_, fired) = await call(err(401, 'mfa_enrollment_required', 'x'));
      expect(fired, isEmpty);
    });

    test('a call without a session does not', () async {
      final (_, fired) = await call(
        err(403, 'mfa_enrollment_required', 'x'),
        token: null,
      );
      expect(fired, isEmpty);
    });
  });
}
