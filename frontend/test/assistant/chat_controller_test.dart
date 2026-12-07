import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/history.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/voice_command.dart';
import 'package:tempo/src/data/playlist_repository.dart';
import 'package:tempo/src/data/providers.dart';

import '../support/fakes.dart' show trackModel;
import 'fake_playback.dart';
import 'support.dart';

class _Rig {
  _Rig({PlaylistRepository? playlists, AssistantTimings? timings}) {
    container = ProviderContainer(
      overrides: [
        assistantBackendProvider.overrideWithValue(backend),
        playbackPortProvider.overrideWithValue(player),
        assistantScopeProvider.overrideWithValue('test|ana'),
        assistantNowProvider.overrideWithValue(() => now),
        deviceOfflineProvider.overrideWith((ref) => network.stream),
        if (timings != null)
          assistantTimingsProvider.overrideWithValue(timings),
        if (playlists != null)
          playlistRepositoryProvider.overrideWithValue(playlists),
      ],
    );
    container.listen(chatControllerProvider, (_, _) {});
  }

  final backend = FakeAssistantBackend();
  final player = FakePlayback();

  /// True when the phone says it has no connection at all.
  final network = StreamController<bool>.broadcast();
  DateTime now = DateTime.utc(2026, 12, 5, 1);
  late final ProviderContainer container;

  ChatController get chat => container.read(chatControllerProvider.notifier);
  ChatState get state => container.read(chatControllerProvider);
  ChatMessage get reply => state.messages.last;

  void dispose() {
    network.close();
    container.dispose();
  }
}

List<AssistantEvent> _reply(
  String text, {
  List<AssistantEvent> before = const [],
  List<AssistantEvent> after = const [],
  int conversation = 5,
  int turns = 1,
}) => [
  const StatusEvent(step: 'thinking', text: 'Thinking'),
  ...before,
  DeltaEvent(text),
  ...after,
  DoneEvent(conversationId: conversation, turns: turns),
];

PlayAction _play(String id, List<int> ids) =>
    PlayAction(id, tracks: [for (final i in ids) card(i)]);

PlaylistRepository _playlistApi(
  List<String> log, {
  int failTrackNumber = -1,
  int playlistId = 9,
}) {
  var added = 0;
  return PlaylistRepository(
    ApiClient(
      baseUrl: Uri.parse('http://tempo.test:8081'),
      httpClient: MockClient((request) async {
        log.add('${request.method} ${request.url.path}');
        http.Response ok(Object body) => http.Response(
          jsonEncode(body),
          200,
          headers: {'content-type': 'application/json'},
        );
        if (request.url.path == '/playlists') return ok({'id': playlistId});
        if (request.method == 'GET') return ok(<Object>[]);
        added++;
        if (added == failTrackNumber) {
          return http.Response(
            jsonEncode({
              'error': {'code': 'internal_error', 'message': 'Disk full.'},
            }),
            500,
            headers: {'content-type': 'application/json'},
          );
        }
        return ok({});
      }),
    ),
  );
}

StoredChat _gymChat({int id = 3, int turns = 2}) => StoredChat(
  id: id,
  title: 'Gym songs',
  turns: turns,
  messages: const [
    StoredMessage(role: ChatRole.user, text: 'play gym songs'),
    StoredMessage(role: ChatRole.assistant, text: 'Playing your gym playlist.'),
    StoredMessage(role: ChatRole.user, text: 'louder'),
    StoredMessage(role: ChatRole.assistant, text: 'Turned it up.'),
  ],
);

AssistantChoice _choice(int id, {String reason = 'You played it last'}) =>
    AssistantChoice(card: card(id), reason: reason);

/// A command the server reads that plays [ids], as the command reader sends it.
VoiceResolution _playing(
  List<int> ids, {
  VoiceAction action = VoiceAction.playAlbum,
  PlayMode mode = PlayMode.replace,
  int? total,
  bool shuffle = false,
}) => VoiceResolution(
  action: action,
  confident: true,
  confidence: 100,
  name: 'Rockstar',
  subtitle: 'A. R. Rahman',
  mode: mode,
  shuffle: shuffle,
  tracks: [for (final id in ids) card(id)],
  total: total ?? ids.length,
);

void main() {
  late _Rig rig;

  setUp(() => rig = _Rig());
  tearDown(() => rig.dispose());

  group('a reply', () {
    test('streams into the thread and ends done', () async {
      rig.backend.script = (_) => _reply(
        'Playing rock.',
        before: [
          CardsEvent(
            kind: CardsKind.results,
            items: [card(1), card(2)],
            total: 2,
          ),
        ],
      );
      final result = await rig.chat.send('play rock');

      expect(result.end, TurnEnd.done);
      expect(result.reply, 'Playing rock.');
      expect(rig.state.messages, hasLength(2));
      expect(rig.state.messages.first.role, ChatRole.user);
      expect(rig.state.messages.first.text, 'play rock');
      expect(rig.reply.role, ChatRole.assistant);
      expect(rig.reply.text, 'Playing rock.');
      expect(rig.reply.cards.single.items.map((c) => c.id), [1, 2]);
      expect(rig.reply.finished, isTrue);
      expect(rig.reply.step, isNull);
      expect(rig.state.busy, isFalse);
      expect(rig.state.conversationId, 5);
    });

    test('shows the step line while it works', () async {
      final send = rig.chat.send('hi');
      await Future<void>.delayed(Duration.zero);
      final call = rig.backend.last;
      call.emit(
        const StatusEvent(
          step: 'tool',
          tool: 'search_library',
          text: 'Searching your library',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(rig.reply.step, 'Searching your library');
      expect(rig.state.busy, isTrue);
      await call.say('Found it.');
      call.emit(const DoneEvent(conversationId: 1, turns: 1));
      await call.finish();
      await send;
      expect(rig.reply.step, isNull);
    });

    test(
      'text arrives piece by piece and the observer hears each piece',
      () async {
        final heard = <String>[];
        rig.backend.script = (_) => [
          const DeltaEvent('Sure'),
          const DeltaEvent(', here'),
          const DeltaEvent(' you go.'),
          const DoneEvent(conversationId: 1, turns: 1),
        ];
        await rig.chat.send('x', onDelta: heard.add);
        expect(heard, ['Sure', ', here', ' you go.']);
        expect(rig.reply.text, 'Sure, here you go.');
      },
    );

    test('the observer is told where speech may flush', () async {
      var boundaries = 0;
      rig.backend.script = (_) => [
        const DeltaEvent('One.'),
        const StatusEvent(
          step: 'tool',
          tool: 'play',
          text: 'Starting playback',
        ),
        const DeltaEvent('Two.'),
        const DoneEvent(conversationId: 1, turns: 1),
      ];
      await rig.chat.send('x', onBoundary: () => boundaries++);
      expect(
        boundaries,
        greaterThanOrEqualTo(2),
        reason: 'a tool step and done',
      );
    });

    test('the next message continues the conversation', () async {
      rig.backend.script = (_) => _reply('One.', conversation: 12);
      await rig.chat.send('first');
      await rig.chat.send('second');
      expect(rig.backend.requests[0].conversationId, isNull);
      expect(rig.backend.requests[1].conversationId, 12);
    });

    test('a new chat forgets the conversation and the thread', () async {
      rig.backend.script = (_) => _reply('One.', conversation: 12);
      await rig.chat.send('first');
      rig.chat.newChat();
      expect(rig.state.messages, isEmpty);
      expect(rig.state.conversationId, isNull);
      await rig.chat.send('again');
      expect(rig.backend.requests.last.conversationId, isNull);
    });

    test('suggests a new chat at turn 12', () async {
      rig.backend.script = (_) => _reply('Ok.', turns: 11);
      await rig.chat.send('a');
      expect(rig.state.suggestNewChat, isFalse);
      rig.backend.script = (_) => _reply('Ok.', turns: 12);
      await rig.chat.send('b');
      expect(rig.state.suggestNewChat, isTrue);
    });

    test('says what is playing and how, and flags voice', () async {
      rig.player.startWith([
        trackModel(3),
        trackModel(4),
      ], pos: const Duration(seconds: 12));
      rig.backend.script = (_) => _reply('Ok.');
      await rig.chat.send('what is this', voice: true);
      final request = rig.backend.requests.single;
      expect(request.message, 'what is this');
      expect(request.voice, isTrue);
      final np = request.nowPlaying!;
      expect(np.state, 'playing');
      expect(np.trackId, 3);
      expect(np.queueIds, [3, 4]);
      expect(np.queueLength, 2);
      expect(np.positionSeconds, 12);
      expect(np.repeat, 'off');
      expect(np.shuffle, isFalse);
      expect(np.volume, 100);
    });

    test('says paused or stopped when it is', () async {
      rig.backend.script = (_) => _reply('Ok.');
      await rig.chat.send('a');
      expect(rig.backend.requests.last.nowPlaying!.state, 'stopped');
      rig.player.startWith([trackModel(3)], isPlaying: false);
      await rig.chat.send('b');
      expect(rig.backend.requests.last.nowPlaying!.state, 'paused');
    });

    test('does not send a second message while one is running', () async {
      final first = rig.chat.send('one');
      await Future<void>.delayed(Duration.zero);
      final second = await rig.chat.send('two');
      expect(second.end, TurnEnd.rejected);
      expect(rig.backend.requests, hasLength(1));
      rig.backend.last.emit(const DoneEvent(conversationId: 1, turns: 1));
      await rig.backend.last.finish();
      await first;
    });

    test('a blank message is not sent', () async {
      final r = await rig.chat.send('   ');
      expect(r.end, TurnEnd.rejected);
      expect(rig.backend.requests, isEmpty);
      expect(rig.state.messages, isEmpty);
    });
  });

  group('actions', () {
    test('a play action moves the real player and shows what it did', () async {
      rig.backend.script = (_) => _reply(
        'Done.',
        before: [
          _play('a1', [7, 8]),
        ],
      );
      final result = await rig.chat.send('play it');
      expect(rig.player.queue.map((t) => t.id), [7, 8]);
      expect(rig.player.playing, isTrue);
      expect(result.startedPlayback, isTrue);
      expect(rig.reply.actions.single.label, 'Playing 2 tracks');
      expect(rig.reply.actions.single.ok, isTrue);
      expect(rig.state.undoableId, 'a1');
    });

    test('a control action moves the player', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.backend.script = (_) => _reply(
        'Paused.',
        before: [const ControlAction('c1', ControlKind.pause)],
      );
      final result = await rig.chat.send('pause');
      expect(rig.player.playing, isFalse);
      expect(result.startedPlayback, isFalse);
    });

    test('an action the server sends twice runs once', () async {
      rig.backend.script = (_) => _reply(
        'Done.',
        before: [
          _play('dup', [7]),
          _play('dup', [7]),
        ],
      );
      await rig.chat.send('go');
      expect(rig.player.calls, ['playNow']);
      expect(rig.reply.actions, hasLength(1));
    });

    test('an action repeated by a later turn runs once', () async {
      rig.backend.script = (_) => _reply(
        'Done.',
        before: [
          _play('dup', [7]),
        ],
      );
      await rig.chat.send('go');
      await rig.chat.send('go again');
      expect(rig.player.calls, ['playNow']);
    });

    test('Undo brings the player back and marks the action undone', () async {
      rig.player.startWith([trackModel(1), trackModel(2)], at: 1);
      rig.backend.script = (_) => _reply(
        'Done.',
        before: [
          _play('a1', [7]),
        ],
      );
      await rig.chat.send('play');
      expect(rig.player.queue.map((t) => t.id), [7]);

      await rig.chat.undo('a1');

      expect(rig.player.queue.map((t) => t.id), [1, 2]);
      expect(rig.player.index, 1);
      expect(rig.reply.actions.single.undone, isTrue);
      expect(rig.state.undoableId, isNull);
    });

    test('Undo is offered for the latest action only', () async {
      rig.backend.script = (r) => _reply(
        'Done.',
        before: [
          _play('first-${r.message}', [7]),
        ],
      );
      await rig.chat.send('a');
      await rig.chat.send('b');
      expect(rig.state.undoableId, 'first-b');
      await rig.chat.undo('first-a');
      expect(rig.player.queue.map((t) => t.id), [7]);
      expect(rig.state.messages[1].actions.single.undone, isFalse);
    });

    test(
      'an action that fails is shown, and reported once in the next request',
      () async {
        rig.player.failWith = StateError('no audio');
        rig.backend.script = (_) => _reply(
          'Playing.',
          before: [
            _play('a1', [7]),
          ],
        );
        await rig.chat.send('play');
        expect(rig.reply.actions.single.ok, isFalse);
        expect(rig.reply.actions.single.label, contains("Couldn't"));

        await rig.chat.send('did it work');
        final failed = rig.backend.requests.last.failedActions;
        expect(failed, hasLength(1));
        expect(failed.single.actionId, 'a1');
        expect(failed.single.type, 'play');
        expect(failed.single.reason, 'player_error');

        await rig.chat.send('and now');
        expect(rig.backend.requests.last.failedActions, isEmpty);
      },
    );

    test('failures are kept when the request never went out', () async {
      rig.player.failWith = StateError('no audio');
      rig.backend.script = (_) => _reply(
        'Playing.',
        before: [
          _play('a1', [7]),
        ],
      );
      await rig.chat.send('play');

      rig.backend.chatError = const HttpStatusException(
        429,
        'Slow down.',
        null,
        'rate_limited',
        Duration(seconds: 3),
      );
      await rig.chat.send('again');
      rig.backend.chatError = null;
      rig.backend.script = (_) => _reply('Ok.');
      await rig.chat.send('once more');
      expect(rig.backend.requests.last.failedActions.single.actionId, 'a1');
    });

    test('tapping a card plays from that track on', () async {
      await rig.chat.playCards([card(1), card(2), card(3)], 1);
      expect(rig.player.queue.map((t) => t.id), [2, 3]);
      expect(rig.player.playing, isTrue);
    });
  });

  group('local commands', () {
    test('pause runs on the phone and never asks the server', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      final result = await rig.chat.send('Pause');
      expect(rig.backend.requests, isEmpty);
      expect(rig.player.playing, isFalse);
      expect(result.end, TurnEnd.local);
      expect(rig.state.messages.first.text, 'Pause');
      expect(rig.reply.actions.single.label, 'Paused');
    });

    test('next, previous and shuffle', () async {
      rig.player.startWith([trackModel(1), trackModel(2), trackModel(3)]);
      await rig.chat.send('next');
      expect(rig.player.index, 1);
      await rig.chat.send('previous');
      expect(rig.player.index, 0);
      await rig.chat.send('shuffle');
      expect(rig.player.shuffle, isTrue);
      expect(rig.backend.requests, isEmpty);
    });

    test('they work with no network and no server', () async {
      rig.network.add(true);
      await Future<void>.delayed(Duration.zero);
      expect(rig.state.offline, isTrue);
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.chat.send('pause');
      expect(rig.player.playing, isFalse);
      expect(rig.reply.error, isNull);
    });

    test('with nothing playing the command says so', () async {
      await rig.chat.send('next');
      expect(rig.reply.actions.single.ok, isFalse);
    });

    test('a local command can be undone', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      await rig.chat.send('pause');
      final id = rig.state.undoableId!;
      await rig.chat.undo(id);
      expect(rig.player.playing, isTrue);
    });
  });

  group('when something goes wrong', () {
    test('an error event ends the turn and keeps the text so far', () async {
      rig.backend.script = (_) => [
        const DeltaEvent('Let me'),
        const ErrorEvent(
          code: 'model_unavailable',
          message: 'The model is unavailable right now.',
          retryable: true,
          retryAfter: Duration(seconds: 10),
        ),
      ];
      final result = await rig.chat.send('hi');
      expect(result.end, TurnEnd.failed);
      expect(rig.reply.text, 'Let me');
      expect(rig.reply.error!.kind, ChatErrorKind.unavailable);
      expect(rig.reply.error!.message, 'The model is unavailable right now.');
      expect(rig.reply.error!.retryable, isTrue);
      expect(rig.state.busy, isFalse);
    });

    test('Retry asks again with the same words', () async {
      rig.backend.script = (_) => [
        const ErrorEvent(
          code: 'model_unavailable',
          message: 'Down.',
          retryable: true,
        ),
      ];
      await rig.chat.send('play jazz');
      rig.backend.script = (_) => _reply('Here is jazz.');
      final result = await rig.chat.retry();
      expect(result!.end, TurnEnd.done);
      expect(rig.backend.requests.last.message, 'play jazz');
      expect(rig.state.messages.map((m) => m.text), [
        'play jazz',
        'Here is jazz.',
      ]);
    });

    test('a stream that ends with no done is a lost connection', () async {
      rig.backend.script = (_) => [const DeltaEvent('Half an')];
      final result = await rig.chat.send('hi');
      expect(result.end, TurnEnd.failed);
      expect(rig.reply.text, 'Half an');
      expect(rig.reply.error!.retryable, isTrue);
      expect(rig.reply.error!.kind, ChatErrorKind.unavailable);
    });

    test('a stream that breaks is an error too', () async {
      final send = rig.chat.send('hi');
      await Future<void>.delayed(Duration.zero);
      rig.backend.last.drop();
      final result = await send;
      expect(result.end, TurnEnd.failed);
      expect(rig.reply.error, isNotNull);
      expect(rig.state.busy, isFalse);
    });

    test('no network before the stream opens means offline', () async {
      rig.backend.chatError = NetworkException(Uri.parse('http://x'));
      final result = await rig.chat.send('hi');
      expect(result.end, TurnEnd.failed);
      expect(rig.state.offline, isTrue);
      expect(rig.reply.error!.kind, ChatErrorKind.offline);
    });

    test('while offline free text is not sent, with the reason', () async {
      rig.network.add(true);
      await Future<void>.delayed(Duration.zero);
      final result = await rig.chat.send('play something');
      expect(result.end, TurnEnd.failed);
      expect(rig.backend.requests, isEmpty);
      expect(rig.reply.error!.kind, ChatErrorKind.offline);
      expect(rig.state.freeTextBlocked, isTrue);
    });

    test('coming back online lets free text through again', () async {
      rig.network.add(true);
      await Future<void>.delayed(Duration.zero);
      rig.network.add(false);
      await Future<void>.delayed(Duration.zero);
      expect(rig.state.offline, isFalse);
      rig.backend.script = (_) => _reply('Hi.');
      expect((await rig.chat.send('hello')).end, TurnEnd.done);
    });

    test('recheck clears offline once the server answers', () async {
      rig.backend.chatError = NetworkException(Uri.parse('http://x'));
      await rig.chat.send('hi');
      expect(rig.state.offline, isTrue);
      await rig.chat.recheck();
      expect(rig.state.offline, isFalse);
    });

    test('recheck stays offline while the server is unreachable', () async {
      rig.backend.chatError = NetworkException(Uri.parse('http://x'));
      await rig.chat.send('hi');
      rig.backend.statusResult = NetworkException(Uri.parse('http://x'));
      await rig.chat.recheck();
      expect(rig.state.offline, isTrue);
    });

    test(
      'the daily limit, in the stream, blocks free text and gives the reset',
      () async {
        final reset = DateTime.utc(2026, 12, 5, 8);
        rig.backend.script = (_) => [
          ErrorEvent(
            code: 'quota_exhausted',
            message: 'Used up for today.',
            resetAt: reset,
            retryAfter: const Duration(hours: 7),
          ),
        ];
        await rig.chat.send('hi');
        expect(rig.reply.error!.kind, ChatErrorKind.limit);
        expect(rig.state.limit!.resetAt, reset);
        expect(rig.state.freeTextBlocked, isTrue);

        final blocked = await rig.chat.send('another');
        expect(blocked.end, TurnEnd.failed);
        expect(rig.backend.requests, hasLength(1), reason: 'no second request');
        expect(rig.reply.error!.kind, ChatErrorKind.limit);
      },
    );

    test('the daily limit before the stream opens does the same', () async {
      rig.backend.chatError = const HttpStatusException(
        429,
        'Used up for today.',
        null,
        'quota_exhausted',
        Duration(hours: 2),
      );
      await rig.chat.send('hi');
      expect(rig.reply.error!.kind, ChatErrorKind.limit);
      expect(
        rig.state.limit!.resetAt,
        rig.now.add(const Duration(hours: 2)),
        reason: 'the wait is turned into a time',
      );
    });

    test('local commands still work with the limit used up', () async {
      rig.backend.chatError = const HttpStatusException(
        429,
        'Used up.',
        null,
        'quota_exhausted',
        Duration(hours: 2),
      );
      await rig.chat.send('hi');
      rig.player.startWith([trackModel(1), trackModel(2)]);
      expect((await rig.chat.send('pause')).end, TurnEnd.local);
      expect(rig.player.playing, isFalse);
    });

    test('the limit ends at the reset time', () async {
      rig.backend.chatError = const HttpStatusException(
        429,
        'Used up.',
        null,
        'quota_exhausted',
        Duration(hours: 2),
      );
      await rig.chat.send('hi');
      expect(rig.state.freeTextBlockedAt(rig.now), isTrue);
      rig.now = rig.now.add(const Duration(hours: 3));
      rig.backend.chatError = null;
      rig.backend.script = (_) => _reply('Back.');
      expect((await rig.chat.send('hello')).end, TurnEnd.done);
    });

    test(
      'a long wait for the message count is a limit, with its time',
      () async {
        rig.backend.chatError = const HttpStatusException(
          429,
          'You have used your 150 assistant messages for the day.',
          null,
          'rate_limited',
          Duration(hours: 5),
        );
        await rig.chat.send('hi');
        expect(rig.reply.error!.kind, ChatErrorKind.limit);
        expect(rig.state.limit!.resetAt, rig.now.add(const Duration(hours: 5)));
      },
    );

    test('a short wait is a pause, and Retry is offered', () async {
      rig.backend.chatError = const HttpStatusException(
        429,
        'That is more than 12 messages a minute.',
        null,
        'rate_limited',
        Duration(seconds: 3),
      );
      await rig.chat.send('hi');
      expect(rig.reply.error!.kind, ChatErrorKind.busy);
      expect(rig.reply.error!.retryable, isTrue);
      expect(rig.reply.error!.retryAfter, const Duration(seconds: 3));
      expect(rig.state.limit, isNull);
    });

    test('the assistant being off is unavailable', () async {
      rig.backend.chatError = const HttpStatusException(
        503,
        'The assistant is turned off on this server.',
        null,
        'assistant_unavailable',
      );
      await rig.chat.send('hi');
      expect(rig.reply.error!.kind, ChatErrorKind.unavailable);
    });

    test('a conversation the server forgot starts over', () async {
      rig.backend.script = (_) => _reply('One.', conversation: 12);
      await rig.chat.send('first');
      rig.backend.script = null;
      rig.backend.chatError = const HttpStatusException(
        404,
        'That conversation was not found.',
        null,
        'not_found',
      );
      await rig.chat.send('second');
      expect(rig.state.conversationId, isNull);
      expect(rig.reply.error!.retryable, isTrue);
    });
  });

  group('stopping a turn', () {
    test('cancel drops the stream and keeps what was said', () async {
      final send = rig.chat.send('tell me a story');
      await Future<void>.delayed(Duration.zero);
      await rig.backend.last.say('Once upon a time');
      rig.chat.cancel();
      final result = await send;
      expect(result.end, TurnEnd.canceled);
      expect(rig.backend.last.canceled, isTrue);
      expect(rig.state.busy, isFalse);
      expect(rig.reply.text, 'Once upon a time');
      expect(rig.reply.error, isNull);
      expect(rig.reply.finished, isTrue);
    });

    test('cancel with nothing running does nothing', () {
      rig.chat.cancel();
      expect(rig.state.busy, isFalse);
    });

    test('a new message can be sent right after a cancel', () async {
      final send = rig.chat.send('one');
      await Future<void>.delayed(Duration.zero);
      rig.chat.cancel();
      await send;
      rig.backend.script = (_) => _reply('Two.');
      expect((await rig.chat.send('two')).end, TurnEnd.done);
    });
  });

  group('steps', () {
    test('build up through a real turn and are gone when it ends', () async {
      final send = rig.chat.send('play something calm');
      await Future<void>.delayed(Duration.zero);
      final call = rig.backend.last;
      expect(rig.reply.steps, ['Thinking']);

      call.emit(const StatusEvent(step: 'thinking', text: 'Thinking'));
      await Future<void>.delayed(Duration.zero);
      expect(rig.reply.steps, ['Thinking'], reason: 'the same step is not new');

      call.emit(
        const StatusEvent(
          step: 'tool',
          tool: 'search_library',
          text: 'Searching your library',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(rig.reply.steps, ['Thinking', 'Searching your library']);
      expect(rig.reply.step, 'Searching your library');

      call.emit(
        const StatusEvent(
          step: 'tool',
          tool: 'play',
          text: 'Starting playback',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(rig.reply.steps, [
        'Thinking',
        'Searching your library',
        'Starting playback',
      ]);
      expect(rig.reply.finished, isFalse);

      await call.say('Here you go.');
      call.emit(const DoneEvent(conversationId: 1, turns: 1));
      await call.finish();
      await send;
      expect(rig.reply.steps, isEmpty);
      expect(rig.reply.step, isNull);
      expect(rig.reply.text, 'Here you go.');
    });

    test('a step the server sends twice in a row shows once', () async {
      final send = rig.chat.send('hi');
      await Future<void>.delayed(Duration.zero);
      const search = StatusEvent(
        step: 'tool',
        tool: 'search_library',
        text: 'Searching your library',
      );
      rig.backend.last.emit(search);
      rig.backend.last.emit(search);
      await Future<void>.delayed(Duration.zero);
      expect(rig.reply.steps, ['Thinking', 'Searching your library']);
      rig.backend.last.emit(const DoneEvent(conversationId: 1, turns: 1));
      await rig.backend.last.finish();
      await send;
    });

    test('are cleared when the turn fails or is stopped', () async {
      rig.backend.script = (_) => [
        const StatusEvent(
          step: 'tool',
          tool: 'search_library',
          text: 'Searching your library',
        ),
        const ErrorEvent(code: 'model_error', message: 'Down.'),
      ];
      await rig.chat.send('one');
      expect(rig.reply.error, isNotNull);
      expect(rig.reply.steps, isEmpty);

      rig.backend.script = null;
      final send = rig.chat.send('two');
      await Future<void>.delayed(Duration.zero);
      rig.backend.last.emit(
        const StatusEvent(
          step: 'tool',
          tool: 'search_library',
          text: 'Searching your library',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(rig.reply.steps, hasLength(2));
      rig.chat.cancel();
      await send;
      expect(rig.reply.steps, isEmpty);
      expect(rig.reply.finished, isTrue);
    });
  });

  group('choices and missing songs', () {
    test('a question with its candidates is kept on the reply', () async {
      rig.backend.script = (_) => _reply(
        'Which one?',
        after: [
          ChoicesEvent(
            question: 'Which Kun Faya Kun?',
            items: [
              _choice(1),
              _choice(2, reason: 'Most played'),
            ],
          ),
        ],
      );
      final result = await rig.chat.send('play kun faya kun');
      expect(result.end, TurnEnd.done);
      final choices = rig.reply.choices!;
      expect(choices.question, 'Which Kun Faya Kun?');
      expect(choices.items.map((c) => c.card.id), [1, 2]);
      expect(choices.items.map((c) => c.reason), [
        'You played it last',
        'Most played',
      ]);
      expect(rig.reply.cards, isEmpty);
      expect(rig.reply.missing, isNull);
    });

    test(
      'a song that is not in the library is kept with the closest',
      () async {
        rig.backend.script = (_) => _reply(
          'I could not find that.',
          after: [
            MissingEvent(query: 'Kun Faya Kun', closest: [card(4), card(5)]),
          ],
        );
        await rig.chat.send('play kun faya kun');
        final missing = rig.reply.missing!;
        expect(missing.query, 'Kun Faya Kun');
        expect(missing.closest.map((c) => c.id), [4, 5]);
        expect(rig.reply.choices, isNull);
      },
    );

    test('a missing song may have nothing close to it', () async {
      rig.backend.script = (_) => _reply(
        'Not here.',
        after: const [MissingEvent(query: 'Nothing', closest: [])],
      );
      await rig.chat.send('play nothing');
      expect(rig.reply.missing!.closest, isEmpty);
    });

    test('they are a place where speech may flush, like cards', () async {
      var boundaries = 0;
      rig.backend.script = (_) => [
        ChoicesEvent(question: '', items: [_choice(1), _choice(2)]),
        const MissingEvent(query: 'x', closest: []),
        const DoneEvent(conversationId: 1, turns: 1),
      ];
      await rig.chat.send('x', onBoundary: () => boundaries++);
      expect(boundaries, 3, reason: 'choices, missing and done');
    });

    for (final (name, event) in <(String, AssistantEvent)>[
      ('a choice', ChoicesEvent(question: '', items: [_choice(1), _choice(2)])),
      ('a missing song', const MissingEvent(query: 'x', closest: [])),
    ]) {
      test('$name counts as the reply starting', () async {
        final r = _Rig(
          timings: const AssistantTimings(
            command: Duration(milliseconds: 60),
            firstReply: Duration(milliseconds: 150),
          ),
        );
        addTearDown(r.dispose);
        final send = r.chat.send('play kun faya kun');
        await Future<void>.delayed(const Duration(milliseconds: 40));
        r.backend.last.emit(event);
        // Past the wait for a first reply, which a step alone would not beat.
        await Future<void>.delayed(const Duration(milliseconds: 200));
        r.backend.last.emit(const DoneEvent(conversationId: 1, turns: 1));
        await r.backend.last.finish();
        final result = await send;
        expect(result.end, TurnEnd.done);
        expect(r.reply.error, isNull);
      });
    }

    test('a step alone does not, and the turn is dropped as slow', () async {
      final r = _Rig(
        timings: const AssistantTimings(
          command: Duration(milliseconds: 60),
          firstReply: Duration(milliseconds: 100),
        ),
      );
      addTearDown(r.dispose);
      final send = r.chat.send('play kun faya kun');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      r.backend.last.emit(
        const StatusEvent(
          step: 'tool',
          tool: 'search_library',
          text: 'Searching your library',
        ),
      );
      final result = await send;
      expect(result.end, TurnEnd.failed);
      expect(result.error!.code, 'assistant_slow');
    });
  });

  group('a command that starts music', () {
    test('gives its reply a Now playing card with the song', () async {
      rig.backend.resolver = (_) => songResolution();
      final result = await rig.chat.send('play munbe vaa');

      expect(result.end, TurnEnd.command);
      final block = rig.reply.cards.single;
      expect(block.kind, CardsKind.played);
      expect(block.items.map((c) => c.id), [7]);
      expect(block.items.single.title, 'Munbe Vaa');
      expect(block.total, 1);
      expect(rig.reply.text, 'Playing Munbe Vaa by A. R. Rahman.');
      expect(rig.reply.actions.single.label, 'Playing Munbe Vaa');
      expect(rig.state.undoableId, 'voice-1');
      expect(rig.reply.finished, isTrue);
    });

    test('lists every song it started and how many there are in all', () async {
      rig.backend.resolver = (_) => _playing([7, 8, 9], total: 12);
      await rig.chat.send('play rockstar');
      final block = rig.reply.cards.single;
      expect(block.kind, CardsKind.played);
      expect(block.items.map((c) => c.id), [7, 8, 9]);
      expect(block.total, 12);
    });

    test('a shuffled start has its card too', () async {
      rig.backend.resolver = (_) => _playing([7, 8, 9], shuffle: true);
      await rig.chat.send('shuffle rockstar');
      expect(rig.reply.cards.single.items, hasLength(3));
      expect(rig.player.shuffle, isTrue);
    });

    test('a guess has one as well, and still says it is a guess', () async {
      rig.backend.resolver = (_) =>
          songResolution(confident: false, confidence: 70);
      await rig.chat.send('play moonbay vaa');
      expect(rig.reply.cards.single.items.single.id, 7);
      expect(rig.reply.text, startsWith('I think you meant'));
    });

    test('Undo still works from the card, and the song stays listed', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.backend.resolver = (_) => songResolution();
      await rig.chat.send('play munbe vaa');
      await rig.chat.undo('voice-1');
      expect(rig.player.queue.map((t) => t.id), [1, 2]);
      expect(rig.reply.actions.single.undone, isTrue);
      expect(rig.reply.cards.single.items.single.id, 7);
    });

    test('play next with a queue only queues, so there is no card', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.backend.resolver = (_) =>
          _playing([7], action: VoiceAction.playNext, mode: PlayMode.next);
      await rig.chat.send('play munbe vaa next');
      expect(rig.player.queue.map((t) => t.id), [1, 7, 2]);
      expect(rig.reply.cards, isEmpty);
      expect(rig.reply.actions.single.label, 'Rockstar plays next');
      expect(rig.state.undoableId, 'voice-1');
    });

    test('add to the queue with a queue has no card', () async {
      rig.player.startWith([trackModel(1)]);
      rig.backend.resolver = (_) => _playing(
        [8, 9],
        action: VoiceAction.addToQueue,
        mode: PlayMode.append,
      );
      await rig.chat.send('queue rockstar');
      expect(rig.reply.cards, isEmpty);
    });

    test(
      'play next with nothing queued starts the song, so it has one',
      () async {
        rig.backend.resolver = (_) =>
            _playing([7], action: VoiceAction.playNext, mode: PlayMode.next);
        await rig.chat.send('play munbe vaa next');
        expect(rig.player.playing, isTrue);
        expect(rig.reply.cards.single.items.single.id, 7);
      },
    );

    test('a start that failed has no card', () async {
      rig.backend.resolver = (_) => songResolution();
      rig.player.failWith = StateError('no audio');
      final result = await rig.chat.send('play munbe vaa');
      expect(result.startedPlayback, isFalse);
      expect(rig.reply.cards, isEmpty);
      expect(rig.reply.actions.single.ok, isFalse);
    });

    test('commands that start nothing have no card', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.backend.resolver = (_) => const VoiceResolution(
        action: VoiceAction.whatIsPlaying,
        confident: true,
      );
      await rig.chat.send("what's playing");
      expect(rig.reply.cards, isEmpty);

      rig.backend.resolver = (_) => const VoiceResolution(
        action: VoiceAction.clearQueue,
        confident: true,
      );
      await rig.chat.send('clear the queue');
      expect(rig.reply.cards, isEmpty);
    });

    test('pause, skip and shuffle on the phone have no card', () async {
      rig.player.startWith([trackModel(1), trackModel(2), trackModel(3)]);
      for (final words in ['pause', 'next', 'previous', 'shuffle']) {
        await rig.chat.send(words);
        expect(rig.reply.cards, isEmpty, reason: words);
        expect(rig.reply.actions, hasLength(1), reason: words);
      }
    });

    test('a command cut off before it started has no card', () async {
      rig.backend.resolver = (_) => songResolution();
      final result = await rig.chat.send(
        'play munbe vaa',
        onAnnounce: (_) async {
          rig.chat.cancel();
          return false;
        },
      );
      expect(result.end, TurnEnd.canceled);
      expect(rig.reply.cards, isEmpty);
      expect(rig.player.queue, isEmpty);
    });
  });

  group('the latest Undo', () {
    Future<void> playSeven() async {
      rig.backend.script = (_) => _reply(
        'Done.',
        before: [
          _play('a1', [7]),
        ],
      );
      await rig.chat.send('play seven');
      expect(rig.state.undoableId, 'a1');
    }

    test('stays through replies that do nothing to the player', () async {
      await playSeven();

      rig.backend.script = (_) => _reply('Hello.');
      await rig.chat.send('how are you');
      expect(rig.state.undoableId, 'a1', reason: 'a plain answer');

      rig.backend.script = (_) => _reply(
        'Found these.',
        before: [
          CardsEvent(kind: CardsKind.results, items: [card(1)], total: 1),
        ],
      );
      await rig.chat.send('find rock');
      expect(rig.state.undoableId, 'a1', reason: 'a search');

      rig.backend.script = (_) => [
        const ErrorEvent(code: 'model_error', message: 'Down.'),
      ];
      await rig.chat.send('boom');
      expect(rig.state.undoableId, 'a1', reason: 'a failed turn');

      rig.backend.script = (_) => _reply(
        'Which?',
        after: [
          ChoicesEvent(question: '', items: [_choice(1), _choice(2)]),
        ],
      );
      await rig.chat.send('play kun');
      expect(rig.state.undoableId, 'a1', reason: 'a question');

      rig.backend.script = null;
      final send = rig.chat.send('stop me');
      await Future<void>.delayed(Duration.zero);
      rig.chat.cancel();
      await send;
      expect(rig.state.undoableId, 'a1', reason: 'a stopped turn');

      rig.backend.chatError = NetworkException(Uri.parse('http://x'));
      await rig.chat.send('offline now');
      expect(rig.state.undoableId, 'a1', reason: 'an unreachable server');

      await rig.chat.recheck();
      await rig.chat.listChats();
      expect(rig.state.undoableId, 'a1', reason: 'asking the server');
    });

    test('stays through a command that is only a question', () async {
      await playSeven();
      rig.backend.resolver = (_) => const VoiceResolution(
        action: VoiceAction.whatIsPlaying,
        confident: true,
      );
      await rig.chat.send("what's playing");
      expect(rig.state.undoableId, 'a1');
      expect(rig.player.queue.map((t) => t.id), [7]);

      await rig.chat.undo('a1');
      expect(rig.state.undoableId, isNull);
    });

    test('stays through saving or discarding a draft', () async {
      final log = <String>[];
      final r = _Rig(playlists: _playlistApi(log));
      addTearDown(r.dispose);
      r.backend.script = (_) => _reply(
        'Draft.',
        before: [
          _play('a1', [7]),
          ConfirmEvent(draftId: 'd1', name: 'Mix', tracks: [card(1)], count: 1),
        ],
      );
      await r.chat.send('play and draft');
      await r.chat.saveDraft(r.reply.id, 'd1');
      r.chat.discardDraft(r.reply.id, 'd1');
      expect(r.state.undoableId, 'a1');
    });

    test('goes to a newer action, which becomes the one to undo', () async {
      await playSeven();
      await rig.chat.send('pause');
      expect(rig.state.undoableId, 'local-1');

      rig.backend.script = (_) => _reply(
        'Playing.',
        before: [
          _play('a2', [8]),
        ],
      );
      await rig.chat.send('play eight');
      expect(rig.state.undoableId, 'a2');
    });

    test('is gone once it has been used', () async {
      await playSeven();
      await rig.chat.undo('a1');
      expect(rig.state.undoableId, isNull);
    });

    test("is gone after New chat, in the player's own record too", () async {
      await playSeven();
      rig.chat.newChat();
      expect(rig.state.undoableId, isNull);

      // A command that does nothing to the player used to read the old Undo
      // back from the executor.
      rig.backend.resolver = (_) => const VoiceResolution(
        action: VoiceAction.whatIsPlaying,
        confident: true,
      );
      await rig.chat.send("what's playing");
      expect(rig.state.undoableId, isNull);
      expect(rig.container.read(actionExecutorProvider).undoableId, isNull);
    });
  });

  group('recheck', () {
    test(
      'sets the limit when the day is used up, and clears Offline',
      () async {
        final reset = DateTime.utc(2026, 12, 5, 8);
        rig.backend.chatError = NetworkException(Uri.parse('http://x'));
        await rig.chat.send('hi');
        expect(rig.state.offline, isTrue);

        rig.backend.statusResult = onStatus(
          health: 'quota_exhausted',
          resetAt: reset,
          left: 0,
        );
        await rig.chat.recheck();

        expect(rig.state.offline, isFalse);
        expect(rig.state.limit, isNotNull);
        expect(rig.state.limit!.resetAt, reset);
        expect(rig.state.freeTextBlocked, isTrue);
      },
    );

    test('clears the limit once the server says the day is open', () async {
      rig.backend.chatError = const HttpStatusException(
        429,
        'Used up.',
        null,
        'quota_exhausted',
        Duration(hours: 2),
      );
      await rig.chat.send('hi');
      expect(rig.state.limit, isNotNull);

      rig.backend.statusResult = onStatus();
      await rig.chat.recheck();

      expect(rig.state.limit, isNull);
      expect(rig.state.freeTextBlocked, isFalse);
      expect(rig.backend.statusCalls, 1);
    });

    test('an unreachable server keeps the limit it knew', () async {
      rig.backend.chatError = const HttpStatusException(
        429,
        'Used up.',
        null,
        'quota_exhausted',
        Duration(hours: 2),
      );
      await rig.chat.send('hi');
      rig.backend.statusResult = NetworkException(Uri.parse('http://x'));
      await rig.chat.recheck();
      expect(rig.state.offline, isTrue);
      expect(rig.state.limit, isNotNull);
    });

    test('a server that answers with an error is reachable', () async {
      rig.network.add(true);
      await Future<void>.delayed(Duration.zero);
      expect(rig.state.offline, isTrue);
      rig.backend.statusResult = const HttpStatusException(503);
      await rig.chat.recheck();
      expect(rig.state.offline, isFalse);
    });
  });

  group('opening an earlier chat', () {
    test('puts its words in the thread and carries on from it', () async {
      rig.backend.script = (_) => _reply('One.', conversation: 12);
      await rig.chat.send('first');
      rig.backend.storedChats[3] = _gymChat();

      final opened = await rig.chat.openChat(3);

      expect(opened, isTrue);
      expect(rig.backend.openedChats, [3]);
      expect(rig.state.messages.map((m) => m.role), [
        ChatRole.user,
        ChatRole.assistant,
        ChatRole.user,
        ChatRole.assistant,
      ]);
      expect(rig.state.messages.map((m) => m.text), [
        'play gym songs',
        'Playing your gym playlist.',
        'louder',
        'Turned it up.',
      ]);
      for (final m in rig.state.messages) {
        expect(m.finished, isTrue);
        expect(m.cards, isEmpty);
        expect(m.actions, isEmpty);
        expect(m.drafts, isEmpty);
        expect(m.steps, isEmpty);
        expect(m.choices, isNull);
        expect(m.missing, isNull);
        expect(m.error, isNull);
      }
      expect(rig.state.conversationId, 3);
      expect(rig.state.turns, 2);
      expect(rig.state.busy, isFalse);

      rig.backend.script = (_) => _reply('Louder.', conversation: 3, turns: 3);
      await rig.chat.send('and a bit more');
      expect(rig.backend.requests.last.conversationId, 3);
      expect(rig.state.turns, 3);
    });

    test('gives the messages ids of their own, in order', () async {
      rig.backend.script = (_) => _reply('One.');
      await rig.chat.send('first');
      final before = rig.state.messages.map((m) => m.id).toSet();
      rig.backend.storedChats[3] = _gymChat();
      await rig.chat.openChat(3);
      final ids = rig.state.messages.map((m) => m.id).toList();
      expect(ids.toSet(), hasLength(4));
      expect(ids.toSet().intersection(before), isEmpty);
      expect([...ids]..sort(), ids);

      rig.backend.script = (_) => _reply('Two.');
      await rig.chat.send('more');
      final all = rig.state.messages.map((m) => m.id).toList();
      expect(all.toSet(), hasLength(6));
    });

    test('leaves out a stored message with no words', () async {
      rig.backend.storedChats[4] = const StoredChat(
        id: 4,
        title: 'Music only',
        turns: 1,
        messages: [
          StoredMessage(role: ChatRole.user, text: 'play jazz'),
          StoredMessage(role: ChatRole.assistant, text: '  '),
        ],
      );
      await rig.chat.openChat(4);
      expect(rig.state.messages.map((m) => m.text), ['play jazz']);
    });

    test('a long chat suggests a new one', () async {
      rig.backend.storedChats[3] = _gymChat(turns: 12);
      await rig.chat.openChat(3);
      expect(rig.state.suggestNewChat, isTrue);
    });

    test('has nothing to undo, from the player or a playlist', () async {
      final log = <String>[];
      final r = _Rig(playlists: _playlistApi(log));
      addTearDown(r.dispose);
      r.player.startWith([trackModel(1), trackModel(2)]);
      r.backend.resolver = (_) => const VoiceResolution(
        action: VoiceAction.addToPlaylist,
        confident: true,
        name: 'Gym',
        playlistId: 4,
      );
      await r.chat.send('add this to gym');
      expect(r.state.undoableId, 'voice-1');
      r.backend.resolver = null;
      r.backend.script = (_) => _reply(
        'Done.',
        before: [
          _play('a1', [7]),
        ],
      );
      await r.chat.send('play seven');
      expect(r.state.undoableId, 'a1');

      r.backend.storedChats[3] = _gymChat();
      await r.chat.openChat(3);

      expect(r.state.undoableId, isNull);
      expect(r.container.read(actionExecutorProvider).undoableId, isNull);
      r.player.calls.clear();
      await r.chat.undo('a1');
      await r.chat.undo('voice-1');
      expect(r.player.calls, isEmpty, reason: 'the player is left alone');
      expect(
        log.where((l) => l.startsWith('DELETE')),
        isEmpty,
        reason: 'the playlist is left alone',
      );
    });

    test('stops a turn that is running', () async {
      final send = rig.chat.send('tell me a story');
      await Future<void>.delayed(Duration.zero);
      await rig.backend.last.say('Once upon a time');
      rig.backend.storedChats[3] = _gymChat();

      final opened = await rig.chat.openChat(3);
      final result = await send;

      expect(opened, isTrue);
      expect(result.end, TurnEnd.canceled);
      expect(rig.backend.last.canceled, isTrue);
      expect(rig.state.busy, isFalse);
      expect(rig.state.messages.map((m) => m.text), [
        'play gym songs',
        'Playing your gym playlist.',
        'louder',
        'Turned it up.',
      ]);
      expect(rig.state.conversationId, 3);
    });

    test('a turn that ends as the chat opens does not rename it', () async {
      final send = rig.chat.send('tell me a story');
      await Future<void>.delayed(Duration.zero);
      // Its end is already on the way when the other chat is opened.
      rig.backend.last.emit(const DoneEvent(conversationId: 99, turns: 5));
      rig.backend.storedChats[3] = _gymChat();
      await rig.chat.openChat(3);
      await send;
      expect(rig.state.conversationId, 3);
      expect(rig.state.turns, 2);
    });

    test('nor does one that ends as New chat is tapped', () async {
      final send = rig.chat.send('tell me a story');
      await Future<void>.delayed(Duration.zero);
      rig.backend.last.emit(const DoneEvent(conversationId: 99, turns: 5));
      rig.chat.newChat();
      await send;
      expect(rig.state.conversationId, isNull);
      expect(rig.state.turns, 0);
      expect(rig.state.messages, isEmpty);
    });

    test('keeps Offline and the limit as they were', () async {
      rig.backend.chatError = const HttpStatusException(
        429,
        'Used up.',
        null,
        'quota_exhausted',
        Duration(hours: 2),
      );
      await rig.chat.send('hi');
      rig.network.add(true);
      await Future<void>.delayed(Duration.zero);
      expect(rig.state.offline, isTrue);
      expect(rig.state.limit, isNotNull);
      rig.backend.storedChats[3] = _gymChat();

      await rig.chat.openChat(3);

      expect(rig.state.offline, isTrue);
      expect(rig.state.limit, isNotNull);
    });

    test('Retry does not send what was asked in the chat before', () async {
      rig.backend.script = (_) => [
        const ErrorEvent(
          code: 'model_error',
          message: 'Down.',
          retryable: true,
        ),
      ];
      await rig.chat.send('play jazz');
      rig.backend.storedChats[3] = _gymChat();
      await rig.chat.openChat(3);
      expect(await rig.chat.retry(), isNull);
      expect(rig.backend.requests, hasLength(1));
    });

    test('one that cannot be read gives false and changes nothing', () async {
      rig.backend.script = (_) => _reply('One.', conversation: 12);
      await rig.chat.send('first');
      final before = rig.state;
      rig.backend.storedChats[9] = const HttpStatusException(
        404,
        'No such chat.',
        null,
        'not_found',
      );
      rig.backend.storedChats[8] = NetworkException(Uri.parse('http://x'));

      expect(await rig.chat.openChat(9), isFalse, reason: 'not found');
      expect(await rig.chat.openChat(8), isFalse, reason: 'no network');
      expect(await rig.chat.openChat(7), isFalse, reason: 'anything else');

      expect(rig.state.messages, same(before.messages));
      expect(rig.state.conversationId, 12);
      expect(rig.state.turns, before.turns);
      expect(rig.state.undoableId, before.undoableId);
    });

    test('a failed read leaves a running turn running', () async {
      final send = rig.chat.send('tell me a story');
      await Future<void>.delayed(Duration.zero);
      expect(await rig.chat.openChat(9), isFalse);
      expect(rig.state.busy, isTrue);
      expect(rig.backend.last.canceled, isFalse);
      rig.backend.last.emit(const DoneEvent(conversationId: 1, turns: 1));
      await rig.backend.last.finish();
      expect((await send).end, TurnEnd.done);
    });

    test('the list of chats comes from the server as it is', () async {
      rig.backend.chatList = [
        ChatSummary(
          id: 3,
          title: 'Gym songs',
          updatedAt: DateTime.utc(2026, 12, 5),
          turns: 2,
        ),
      ];
      final chats = await rig.chat.listChats();
      expect(chats.single.id, 3);
      expect(chats.single.title, 'Gym songs');

      rig.backend.chatList = NetworkException(Uri.parse('http://x'));
      await expectLater(rig.chat.listChats(), throwsA(isA<NetworkException>()));
    });
  });

  group('a playlist draft', () {
    ConfirmEvent draft({int n = 3}) => ConfirmEvent(
      draftId: 'd1',
      name: 'Rock mix',
      tracks: [for (var i = 1; i <= n; i++) card(i)],
      count: n,
    );

    test('arrives as a card and saves nothing by itself', () async {
      final log = <String>[];
      final rig2 = _Rig(playlists: _playlistApi(log));
      addTearDown(rig2.dispose);
      rig2.backend.script = (_) =>
          _reply('Here is a draft.', before: [draft()]);
      await rig2.chat.send('make a playlist');
      final d = rig2.reply.drafts.single;
      expect(d.name, 'Rock mix');
      expect(d.count, 3);
      expect(d.status, DraftStatus.pending);
      expect(log, isEmpty);
    });

    test('is saved on the tap: the playlist, then every track', () async {
      final log = <String>[];
      final rig2 = _Rig(playlists: _playlistApi(log));
      addTearDown(rig2.dispose);
      rig2.backend.script = (_) => _reply('Draft.', before: [draft()]);
      await rig2.chat.send('make a playlist');

      await rig2.chat.saveDraft(rig2.reply.id, 'd1');

      expect(log, [
        'POST /playlists',
        'POST /playlists/9/tracks',
        'POST /playlists/9/tracks',
        'POST /playlists/9/tracks',
      ]);
      expect(rig2.reply.drafts.single.status, DraftStatus.saved);
    });

    test('a second tap while saving does nothing', () async {
      final log = <String>[];
      final rig2 = _Rig(playlists: _playlistApi(log));
      addTearDown(rig2.dispose);
      rig2.backend.script = (_) => _reply('Draft.', before: [draft()]);
      await rig2.chat.send('make a playlist');
      final first = rig2.chat.saveDraft(rig2.reply.id, 'd1');
      final second = rig2.chat.saveDraft(rig2.reply.id, 'd1');
      await Future.wait([first, second]);
      expect(log.where((l) => l == 'POST /playlists'), hasLength(1));
    });

    test(
      'a failure part way is shown, and retry finishes without a copy',
      () async {
        final log = <String>[];
        final rig2 = _Rig(playlists: _playlistApi(log, failTrackNumber: 2));
        addTearDown(rig2.dispose);
        rig2.backend.script = (_) => _reply('Draft.', before: [draft()]);
        await rig2.chat.send('make a playlist');

        await rig2.chat.saveDraft(rig2.reply.id, 'd1');
        var d = rig2.reply.drafts.single;
        expect(d.status, DraftStatus.failed);
        expect(d.error, isNotEmpty);
        expect(d.added, 1);

        log.clear();
        await rig2.chat.saveDraft(rig2.reply.id, 'd1');
        d = rig2.reply.drafts.single;
        expect(d.status, DraftStatus.saved);
        expect(log.where((l) => l == 'POST /playlists'), isEmpty);
        expect(log, hasLength(2), reason: 'only the two tracks still missing');
      },
    );

    test('discarding saves nothing', () async {
      final log = <String>[];
      final rig2 = _Rig(playlists: _playlistApi(log));
      addTearDown(rig2.dispose);
      rig2.backend.script = (_) => _reply('Draft.', before: [draft()]);
      await rig2.chat.send('make a playlist');
      rig2.chat.discardDraft(rig2.reply.id, 'd1');
      expect(rig2.reply.drafts.single.status, DraftStatus.discarded);
      await rig2.chat.saveDraft(rig2.reply.id, 'd1');
      expect(log, isEmpty);
    });
  });
}
