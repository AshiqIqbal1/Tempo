import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/backend.dart';
import 'package:tempo/src/assistant/chat_state.dart';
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

  group('earlier chats', () {
    test('chats reads GET /api/v1/assistant/chats, newest first', () async {
      final sent = <http.BaseRequest>[];
      final api = _api(
        (_, _) async => _json({
          'items': [
            {
              'id': 3,
              'title': 'Gym songs',
              'updated_at': '2026-12-05T08:30:00Z',
              'turns': 4,
            },
            {
              'id': 2,
              'title': 'Sad songs',
              'updated_at': '2026-12-04T21:00:00+00:00',
              'turns': 1,
            },
          ],
        }),
        sent,
      );
      final chats = await api.chats();
      expect(sent.single.method, 'GET');
      expect(sent.single.url.path, '/api/v1/assistant/chats');
      expect(sent.single.headers['Authorization'], 'Bearer tok');
      expect(chats.map((c) => c.id), [3, 2]);
      expect(chats.first.title, 'Gym songs');
      expect(chats.first.turns, 4);
      expect(chats.first.updatedAt, DateTime.utc(2026, 12, 5, 8, 30));
      expect(chats.last.updatedAt, DateTime.utc(2026, 12, 4, 21));
    });

    test('no chats is an empty list', () async {
      final api = _api((_, _) async => _json({'items': []}), []);
      expect(await api.chats(), isEmpty);
    });

    test('a chat that cannot be read is skipped, the rest are kept', () async {
      final api = _api(
        (_, _) async => _json({
          'items': [
            {'title': 'no id', 'updated_at': '2026-12-05T08:30:00Z'},
            {'id': 4, 'title': 'No time'},
            {'id': 5, 'title': 'Bad time', 'updated_at': 'yesterday'},
            'not a chat',
            {
              'id': 6,
              'title': 'Fine',
              'updated_at': '2026-12-05T08:30:00Z',
              'turns': 2,
            },
          ],
        }),
        [],
      );
      expect((await api.chats()).map((c) => c.id), [6]);
    });

    test('an answer that is not a list of chats is a bad response', () async {
      await expectLater(
        _api((_, _) async => _json([1, 2]), []).chats(),
        throwsA(isA<BadResponseException>()),
      );
      await expectLater(
        _api((_, _) async => _json({'items': 'nope'}), []).chats(),
        throwsA(isA<BadResponseException>()),
      );
      await expectLater(
        _api((_, _) async => _json({}), []).chats(),
        throwsA(isA<BadResponseException>()),
      );
    });

    test('a refusal on the list is thrown with its status', () async {
      final api = _api(
        (_, _) async => _json({
          'error': {'code': 'assistant_unavailable', 'message': 'Off.'},
        }, 503),
        [],
      );
      await expectLater(
        api.chats(),
        throwsA(
          isA<HttpStatusException>()
              .having((e) => e.statusCode, 'status', 503)
              .having((e) => e.code, 'code', 'assistant_unavailable'),
        ),
      );
    });

    test('storedChat reads GET /api/v1/assistant/chats/{id}', () async {
      final sent = <http.BaseRequest>[];
      final api = _api(
        (_, _) async => _json({
          'id': 3,
          'title': 'Gym songs',
          'turns': 2,
          'messages': [
            {'role': 'user', 'text': 'play gym songs'},
            {'role': 'assistant', 'text': 'Playing your gym playlist.'},
            {'role': 'user', 'text': 'louder'},
            {'role': 'assistant', 'text': 'Turned it up.'},
          ],
        }),
        sent,
      );
      final chat = await api.storedChat(3);
      expect(sent.single.method, 'GET');
      expect(sent.single.url.path, '/api/v1/assistant/chats/3');
      expect(sent.single.headers['Authorization'], 'Bearer tok');
      expect(chat.id, 3);
      expect(chat.title, 'Gym songs');
      expect(chat.turns, 2);
      expect(chat.messages.map((m) => m.role), [
        ChatRole.user,
        ChatRole.assistant,
        ChatRole.user,
        ChatRole.assistant,
      ]);
      expect(chat.messages.map((m) => m.text), [
        'play gym songs',
        'Playing your gym playlist.',
        'louder',
        'Turned it up.',
      ]);
    });

    test('a message with an unknown role or no words is skipped', () async {
      final api = _api(
        (_, _) async => _json({
          'id': 3,
          'title': 'Gym songs',
          'turns': 1,
          'messages': [
            {'role': 'system', 'text': 'be nice'},
            {'role': 'user'},
            'nope',
            {'role': 'user', 'text': 'hi'},
          ],
        }),
        [],
      );
      final chat = await api.storedChat(3);
      expect(chat.messages.map((m) => m.text), ['hi']);
    });

    test('a chat with no messages key is empty', () async {
      final api = _api(
        (_, _) async => _json({'id': 3, 'title': 'Empty', 'turns': 0}),
        [],
      );
      expect((await api.storedChat(3)).messages, isEmpty);
    });

    test('a chat that is not there is a 404 with its code', () async {
      final sent = <http.BaseRequest>[];
      final api = _api(
        (_, _) async => _json({
          'error': {'code': 'not_found', 'message': 'No such chat.'},
        }, 404),
        sent,
      );
      await expectLater(
        api.storedChat(99),
        throwsA(
          isA<HttpStatusException>()
              .having((e) => e.statusCode, 'status', 404)
              .having((e) => e.code, 'code', 'not_found'),
        ),
      );
      expect(sent.single.url.path, '/api/v1/assistant/chats/99');
    });

    test('an answer that is not a chat is a bad response', () async {
      await expectLater(
        _api((_, _) async => _json([1]), []).storedChat(3),
        throwsA(isA<BadResponseException>()),
      );
      await expectLater(
        _api((_, _) async => _json({'title': 'no id'}), []).storedChat(3),
        throwsA(isA<BadResponseException>()),
      );
    });
  });
}
