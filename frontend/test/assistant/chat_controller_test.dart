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
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/data/playlist_repository.dart';
import 'package:tempo/src/data/providers.dart';

import '../support/fakes.dart' show trackModel;
import 'fake_playback.dart';
import 'support.dart';

class _Rig {
  _Rig({PlaylistRepository? playlists}) {
    container = ProviderContainer(
      overrides: [
        assistantBackendProvider.overrideWithValue(backend),
        playbackPortProvider.overrideWithValue(player),
        assistantScopeProvider.overrideWithValue('test|ana'),
        assistantNowProvider.overrideWithValue(() => now),
        deviceOfflineProvider.overrideWith((ref) => network.stream),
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
