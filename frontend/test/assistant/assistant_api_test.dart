import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/backend.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/request.dart';

final _server = Uri.parse('http://tempo.test:8081');

http.StreamedResponse _json(Object body, [int status = 200]) =>
    http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(body))),
      status,
      headers: {'content-type': 'application/json'},
    );

AssistantApi _api(
  Future<http.StreamedResponse> Function(http.BaseRequest, String body) answer,
  List<http.BaseRequest> sent,
) => AssistantApi(
  ApiClient(
    httpClient: MockClient.streaming((request, bodyStream) async {
      sent.add(request);
      return answer(request, await utf8.decodeStream(bodyStream));
    }),
    baseUrl: _server,
    tokenReader: () => 'tok',
  ),
);

void main() {
  test('status reads GET /api/v1/assistant/status', () async {
    final sent = <http.BaseRequest>[];
    final api = _api(
      (_, _) async => _json({
        'enabled': true,
        'health': 'ok',
        'provider': 'gemini',
        'messages_left_today': 9,
        'limits': {'message_chars': 2000},
      }),
      sent,
    );
    final status = await api.status();
    expect(sent.single.method, 'GET');
    expect(sent.single.url.path, '/api/v1/assistant/status');
    expect(status.isOn, isTrue);
    expect(status.messagesLeftToday, 9);
  });

  test('status that is not a status is a BadResponseException', () async {
    final api = _api((_, _) async => _json([1, 2]), []);
    await expectLater(api.status(), throwsA(isA<BadResponseException>()));
  });

  test('consent reads GET /api/v1/assistant/consent', () async {
    final sent = <http.BaseRequest>[];
    final api = _api(
      (_, _) async => _json({
        'version': 1,
        'recipient': 'Google',
        'text': 'Sent to Google.',
        'sent': ['x'],
        'not_sent': ['y'],
      }),
      sent,
    );
    final consent = await api.consent();
    expect(sent.single.url.path, '/api/v1/assistant/consent');
    expect(consent.text, 'Sent to Google.');
  });

  group('chat', () {
    test('posts only the fields the server accepts', () async {
      final sent = <http.BaseRequest>[];
      late String body;
      final api = _api((_, b) async {
        body = b;
        return http.StreamedResponse(const Stream.empty(), 200);
      }, sent);
      final call = await api.chat(
        const ChatRequest(
          message: 'play something',
          conversationId: 7,
          voice: true,
          nowPlaying: NowPlaying(
            state: 'playing',
            trackId: 3,
            positionSeconds: 12.5,
            queueIds: [3, 4],
            queueLength: 2,
            repeat: 'off',
            shuffle: false,
            volume: 80,
          ),
          failedActions: [
            FailedAction(actionId: 'a1', type: 'play', reason: 'no queue'),
          ],
        ),
      );
      await call.events.drain<void>();
      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/api/v1/assistant/chat');
      expect(jsonDecode(body), {
        'message': 'play something',
        'conversation_id': 7,
        'voice': true,
        'now_playing': {
          'state': 'playing',
          'track_id': 3,
          'position_seconds': 12.5,
          'queue_ids': [3, 4],
          'queue_length': 2,
          'repeat': 'off',
          'shuffle': false,
          'volume': 80,
        },
        'failed_actions': [
          {'action_id': 'a1', 'type': 'play', 'reason': 'no queue'},
        ],
      });
    });

    test('a bare message is just the message', () async {
      late String body;
      final api = _api((_, b) async {
        body = b;
        return http.StreamedResponse(const Stream.empty(), 200);
      }, []);
      final call = await api.chat(const ChatRequest(message: 'hi'));
      await call.events.drain<void>();
      expect(jsonDecode(body), {'message': 'hi'});
    });

    test('the replies arrive as events, however the bytes are cut', () async {
      const stream =
          'event: status\ndata: {"step":"thinking","text":"Thinking"}\n\n'
          'event: delta\ndata: {"text":"Playing "}\n\n'
          'event: delta\ndata: {"text":"it."}\n\n'
          'event: done\ndata: {"conversation_id":2,"turns":1}\n\n';
      final bytes = utf8.encode(stream);
      final api = _api((_, _) async {
        return http.StreamedResponse(
          Stream.fromIterable([
            for (var i = 0; i < bytes.length; i += 7)
              bytes.sublist(i, (i + 7).clamp(0, bytes.length)),
          ]),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }, []);
      final call = await api.chat(const ChatRequest(message: 'x'));
      final events = await call.events.toList();
      expect(events.map((e) => e.runtimeType), [
        StatusEvent,
        DeltaEvent,
        DeltaEvent,
        DoneEvent,
      ]);
      expect(
        events.whereType<DeltaEvent>().map((d) => d.text).join(),
        'Playing it.',
      );
    });

    test(
      'a refusal before the stream is thrown with its code and wait',
      () async {
        final api = _api(
          (_, _) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode({
                  'error': {'code': 'quota_exhausted', 'message': 'Used up.'},
                }),
              ),
            ),
            429,
            headers: {'retry-after': '120', 'content-type': 'application/json'},
          ),
          [],
        );
        await expectLater(
          api.chat(const ChatRequest(message: 'x')),
          throwsA(
            isA<HttpStatusException>()
                .having((e) => e.code, 'code', 'quota_exhausted')
                .having(
                  (e) => e.retryAfter,
                  'wait',
                  const Duration(minutes: 2),
                ),
          ),
        );
      },
    );

    test('cancel drops the connection', () async {
      final feed = StreamController<List<int>>();
      Future<void>? aborted;
      final api = _api((request, _) async {
        aborted = (request as http.Abortable).abortTrigger;
        return http.StreamedResponse(feed.stream, 200);
      }, []);
      final call = await api.chat(const ChatRequest(message: 'x'));
      final done = call.events.drain<void>();
      feed.add(utf8.encode('event: delta\ndata: {"text":"a"}\n\n'));
      await Future<void>.delayed(Duration.zero);
      call.cancel();
      await done;
      var dropped = false;
      await aborted!.then((_) => dropped = true);
      expect(dropped, isTrue);
    });
  });
}
