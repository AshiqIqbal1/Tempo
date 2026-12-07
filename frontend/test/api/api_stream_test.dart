import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';

final _server = Uri.parse('http://tempo.test:8081');

/// A streamed answer whose body the test feeds by hand.
class _Feed {
  final controller = StreamController<List<int>>();

  void add(String text) => controller.add(utf8.encode(text));

  Future<void> close() => controller.close();
}

ApiClient _client(
  Future<http.StreamedResponse> Function(http.BaseRequest) handler, {
  String? Function()? token,
  void Function(String token)? onSessionExpired,
  Duration requestTimeout = const Duration(seconds: 5),
}) => ApiClient(
  httpClient: MockClient.streaming((request, body) async => handler(request)),
  baseUrl: _server,
  tokenReader: token,
  onSessionExpired: onSessionExpired,
  requestTimeout: requestTimeout,
);

http.StreamedResponse _ok(Stream<List<int>> body) => http.StreamedResponse(
  body,
  200,
  headers: {'content-type': 'text/event-stream'},
);

http.StreamedResponse _error(
  int status,
  String code,
  String message, {
  Map<String, String> headers = const {},
}) => http.StreamedResponse(
  Stream.value(
    utf8.encode(
      jsonEncode({
        'error': {'code': code, 'message': message},
      }),
    ),
  ),
  status,
  headers: {'content-type': 'application/json', ...headers},
);

void main() {
  group('postStream', () {
    test('posts the body as JSON with the session token and asks for an '
        'event stream', () async {
      late http.BaseRequest seen;
      String? seenBody;
      final api = ApiClient(
        httpClient: MockClient.streaming((request, body) async {
          seen = request;
          seenBody = await utf8.decodeStream(body);
          return _ok(const Stream.empty());
        }),
        baseUrl: _server,
        tokenReader: () => 'tok-9',
      );
      final stream = await api.postStream('/api/v1/assistant/chat', {
        'message': 'hi',
      });
      await stream.bytes.drain<void>();
      expect(seen.method, 'POST');
      expect(
        seen.url,
        Uri.parse('http://tempo.test:8081/api/v1/assistant/chat'),
      );
      expect(seen.headers['authorization'], 'Bearer tok-9');
      expect(seen.headers['accept'], 'text/event-stream');
      expect(seen.headers['content-type'], startsWith('application/json'));
      expect(jsonDecode(seenBody!), {'message': 'hi'});
    });

    test('hands over the bytes as they arrive, not at the end', () async {
      final feed = _Feed();
      final api = _client((_) async => _ok(feed.controller.stream));
      final stream = await api.postStream('/chat', {});
      final seen = <String>[];
      final done = stream.bytes
          .listen((b) => seen.add(utf8.decode(b)))
          .asFuture<void>();
      feed.add('one');
      await Future<void>.delayed(Duration.zero);
      expect(seen, ['one'], reason: 'the first chunk is here before the end');
      feed.add('two');
      await feed.close();
      await done;
      expect(seen, ['one', 'two']);
    });

    test(
      'an error answer is the server message, code and Retry-After',
      () async {
        final api = _client(
          (_) async => _error(
            429,
            'quota_exhausted',
            'Used up for today.',
            headers: {'retry-after': '3600'},
          ),
        );
        await expectLater(
          api.postStream('/chat', {}),
          throwsA(
            isA<HttpStatusException>()
                .having((e) => e.statusCode, 'status', 429)
                .having((e) => e.message, 'message', 'Used up for today.')
                .having((e) => e.code, 'code', 'quota_exhausted')
                .having(
                  (e) => e.retryAfter,
                  'retryAfter',
                  const Duration(hours: 1),
                ),
          ),
        );
      },
    );

    test(
      'an answer that is not the error envelope still has a status',
      () async {
        final api = _client(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode('<html>bad gateway</html>')),
            502,
          ),
        );
        await expectLater(
          api.postStream('/chat', {}),
          throwsA(
            isA<HttpStatusException>()
                .having((e) => e.statusCode, 'status', 502)
                .having((e) => e.code, 'code', isNull)
                .having((e) => e.retryAfter, 'retryAfter', isNull),
          ),
        );
      },
    );

    test('401 session_expired signs out once and throws', () async {
      var expired = 0;
      final api = _client(
        (_) async => _error(401, 'session_expired', 'Gone.'),
        token: () => 'tok',
        onSessionExpired: (_) => expired++,
      );
      await expectLater(
        api.postStream('/chat', {}),
        throwsA(isA<SessionExpiredException>()),
      );
      expect(expired, 1);
    });

    test('a refused connection is a NetworkException', () async {
      final api = _client((_) async => throw http.ClientException('refused'));
      await expectLater(
        api.postStream('/chat', {}),
        throwsA(isA<NetworkException>()),
      );
    });

    test(
      'no answer within the request timeout is an ApiTimeoutException',
      () async {
        final api = _client(
          (_) => Completer<http.StreamedResponse>().future,
          requestTimeout: const Duration(milliseconds: 40),
        );
        await expectLater(
          api.postStream('/chat', {}),
          throwsA(isA<ApiTimeoutException>()),
        );
      },
    );

    test('a stream that goes quiet after it opened times out', () async {
      final feed = _Feed();
      final api = _client((_) async => _ok(feed.controller.stream));
      final stream = await api.postStream(
        '/chat',
        {},
        idleTimeout: const Duration(milliseconds: 40),
      );
      await expectLater(
        stream.bytes.drain<void>(),
        throwsA(isA<ApiTimeoutException>()),
      );
    });

    test('cancel aborts the request and ends the stream', () async {
      final feed = _Feed();
      Future<void>? aborted;
      final api = _client((request) async {
        aborted = (request as http.Abortable).abortTrigger;
        return _ok(feed.controller.stream);
      });
      final stream = await api.postStream('/chat', {});
      var ended = false;
      final done = stream.bytes.drain<void>().then((_) => ended = true);
      feed.add('partial');
      await Future<void>.delayed(Duration.zero);
      expect(ended, isFalse);

      stream.cancel();
      await done;

      expect(ended, isTrue, reason: 'the stream closes after cancel');
      var abortSeen = false;
      await aborted!.then((_) => abortSeen = true);
      expect(abortSeen, isTrue, reason: 'the connection is dropped');
    });

    test('cancel stays quiet when the dropped connection reports its abort, '
        'as http does with RequestAbortedException, even before anyone '
        'listens', () async {
      final feed = _Feed();
      final api = _client((request) async {
        final trigger = (request as http.Abortable).abortTrigger!;
        unawaited(
          trigger.then(
            (_) => feed.controller.addError(
              http.RequestAbortedException(request.url),
            ),
          ),
        );
        return _ok(feed.controller.stream);
      });
      final stream = await api.postStream('/chat', {});
      feed.add('partial');
      await Future<void>.delayed(Duration.zero);

      stream.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final received = <Object>[];
      await stream.bytes
          .handleError((Object e) => received.add(e))
          .drain<void>();
      expect(received, isEmpty, reason: 'a cancelled stream reports nothing');
    });
  });
}
