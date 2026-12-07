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
import 'package:tempo/src/assistant/voice_command.dart';
import 'package:tempo/src/data/playlist_repository.dart';
import 'package:tempo/src/data/providers.dart';

import '../support/fakes.dart' show trackJson, trackModel;
import 'fake_playback.dart';
import 'support.dart';

/// The chat with the server's command reader in front of the assistant.
class _Rig {
  _Rig() {
    container = ProviderContainer(
      overrides: [
        assistantBackendProvider.overrideWithValue(backend),
        playbackPortProvider.overrideWithValue(player),
        assistantScopeProvider.overrideWithValue('test|ana'),
        deviceOfflineProvider.overrideWith((ref) => network.stream),
        playlistRepositoryProvider.overrideWithValue(playlists),
        assistantTimingsProvider.overrideWithValue(
          const AssistantTimings(
            command: Duration(milliseconds: 60),
            firstReply: Duration(milliseconds: 80),
          ),
        ),
      ],
    );
    container.listen(chatControllerProvider, (_, _) {});
  }

  final backend = FakeAssistantBackend();
  final player = FakePlayback();
  final network = StreamController<bool>.broadcast();

  /// What the playlist API was asked, and whether it should refuse.
  final List<String> log = [];
  bool refusePlaylistChanges = false;

  /// The track ids each playlist already holds.
  final Map<int, List<int>> held = {};

  late final PlaylistRepository playlists = PlaylistRepository(
    ApiClient(
      baseUrl: Uri.parse('http://tempo.test:8081'),
      httpClient: MockClient((request) async {
        log.add('${request.method} ${request.url.path}');
        if (refusePlaylistChanges) {
          return http.Response(
            jsonEncode({
              'error': {'code': 'internal_error', 'message': 'Disk full.'},
            }),
            500,
            headers: {'content-type': 'application/json'},
          );
        }
        final listed = RegExp(
          r'^/playlists/(\d+)/tracks$',
        ).firstMatch(request.url.path);
        return http.Response(
          jsonEncode(
            request.method == 'POST' && request.url.path == '/playlists'
                ? {'id': 9}
                : request.method == 'GET' && listed != null
                ? [
                    for (final id in held[int.parse(listed[1]!)] ?? const [])
                      trackJson(id),
                  ]
                : {},
          ),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    ),
  );

  late final ProviderContainer container;

  ChatController get chat => container.read(chatControllerProvider.notifier);
  ChatState get state => container.read(chatControllerProvider);
  ChatMessage get reply => state.messages.last;

  /// Every sentence is [resolution].
  void resolveTo(VoiceResolution? resolution) =>
      backend.resolver = (_) => resolution;

  List<int> get queued => [for (final t in player.queue) t.id];

  void dispose() {
    network.close();
    container.dispose();
  }
}

VoiceResolution _tracks(
  VoiceAction action, {
  required String name,
  String subtitle = '',
  bool confident = true,
  PlayMode mode = PlayMode.replace,
  bool shuffle = false,
  List<int> ids = const [7, 8, 9],
  int playlistId = 0,
}) => VoiceResolution(
  action: action,
  confident: confident,
  confidence: confident ? 100 : 70,
  name: name,
  subtitle: subtitle,
  mode: mode,
  shuffle: shuffle,
  tracks: [for (final id in ids) card(id)],
  total: ids.length,
  playlistId: playlistId,
);

VoiceResolution _action(
  VoiceAction action, {
  String name = '',
  int playlistId = 0,
  bool confident = true,
}) => VoiceResolution(
  action: action,
  confident: confident,
  name: name,
  playlistId: playlistId,
);

void main() {
  late _Rig rig;
  setUp(() => rig = _Rig());
  tearDown(() => rig.dispose());

  group('a command the server reads', () {
    test('plays at once and does not ask the assistant', () async {
      rig.resolveTo(songResolution());
      final result = await rig.chat.send('play munbe vaa');

      expect(rig.backend.resolved, ['play munbe vaa']);
      expect(rig.backend.requests, isEmpty);
      expect(rig.queued, [7]);
      expect(rig.player.playing, isTrue);
      expect(result.end, TurnEnd.command);
      expect(result.startedPlayback, isTrue);
      expect(result.undoId, 'voice-1');
      expect(result.reply, 'Playing Munbe Vaa by A. R. Rahman.');
      expect(rig.state.busy, isFalse);
    });

    test('the thread shows what was heard and what was picked', () async {
      rig.resolveTo(songResolution());
      await rig.chat.send('play munbe vaa', voice: true);

      final [heard, picked] = rig.state.messages;
      expect(heard.role, ChatRole.user);
      expect(heard.text, 'play munbe vaa');
      expect(heard.voice, isTrue);
      expect(picked.role, ChatRole.assistant);
      expect(picked.text, 'Playing Munbe Vaa by A. R. Rahman.');
      expect(picked.finished, isTrue);
      expect(picked.actions.single.label, 'Playing Munbe Vaa');
      expect(picked.actions.single.ok, isTrue);
      expect(rig.state.undoableId, 'voice-1');
    });

    test('a guess says it is a guess, and still plays', () async {
      rig.resolveTo(songResolution(confident: false, confidence: 72));
      final result = await rig.chat.send('play moonbay vaa');

      expect(
        result.reply,
        'I think you meant Munbe Vaa by A. R. Rahman. Playing it.',
      );
      expect(rig.queued, [7]);
      expect(rig.reply.actions.single.label, 'Playing Munbe Vaa');
    });

    test('Undo puts the player back as it was', () async {
      rig.player.startWith([trackModel(1), trackModel(2)], at: 1);
      rig.resolveTo(songResolution());
      await rig.chat.send('play munbe vaa');
      expect(rig.queued, [7]);

      await rig.chat.undo('voice-1');

      expect(rig.queued, [1, 2]);
      expect(rig.player.index, 1);
      expect(rig.reply.actions.single.undone, isTrue);
      expect(rig.state.undoableId, isNull);
    });

    test(
      'an album, a playlist and an artist are named for what they are',
      () async {
        Future<String> say(VoiceResolution r) async {
          rig.resolveTo(r);
          return (await rig.chat.send('go')).reply;
        }

        expect(
          await say(
            _tracks(
              VoiceAction.playAlbum,
              name: 'Sillunu Oru Kaadhal',
              subtitle: 'A. R. Rahman',
            ),
          ),
          'Playing the album Sillunu Oru Kaadhal by A. R. Rahman.',
        );
        expect(
          await say(
            _tracks(VoiceAction.playPlaylist, name: 'Gym', playlistId: 4),
          ),
          'Playing the playlist Gym.',
        );
        expect(
          await say(_tracks(VoiceAction.playArtist, name: 'Daft Punk')),
          'Playing Daft Punk.',
        );
        expect(
          await say(
            _tracks(VoiceAction.playPlaylist, name: 'Gym', shuffle: true),
          ),
          'Shuffling the playlist Gym.',
        );
        expect(rig.player.shuffle, isTrue);
      },
    );

    test('play next and add to the queue go after what is playing', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.resolveTo(
        _tracks(
          VoiceAction.playNext,
          name: 'Munbe Vaa',
          subtitle: 'A. R. Rahman',
          mode: PlayMode.next,
          ids: [7],
        ),
      );
      var result = await rig.chat.send('play munbe vaa next');
      expect(result.reply, 'Munbe Vaa by A. R. Rahman plays next.');
      expect(rig.queued, [1, 7, 2]);
      expect(rig.reply.actions.single.label, 'Munbe Vaa plays next');

      rig.resolveTo(
        _tracks(
          VoiceAction.addToQueue,
          name: 'Gym',
          mode: PlayMode.append,
          ids: [8, 9],
        ),
      );
      result = await rig.chat.send('queue gym');
      expect(result.reply, 'Added Gym to the queue.');
      expect(rig.queued, [1, 7, 2, 8, 9]);
    });

    test('with nothing queued, play next just plays', () async {
      rig.resolveTo(
        _tracks(
          VoiceAction.playNext,
          name: 'Munbe Vaa',
          mode: PlayMode.next,
          ids: [7],
        ),
      );
      final result = await rig.chat.send('play munbe vaa next');
      expect(result.reply, 'Playing Munbe Vaa.');
      expect(rig.queued, [7]);
      expect(rig.player.playing, isTrue);
    });

    test('clear the queue empties it, and Undo brings it back', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.resolveTo(_action(VoiceAction.clearQueue));
      final result = await rig.chat.send('clear the queue');

      expect(result.reply, 'Cleared the queue.');
      expect(rig.queued, isEmpty);
      expect(result.undoId, 'voice-1');

      await rig.chat.undo('voice-1');
      expect(rig.queued, [1, 2]);
    });

    test('clearing a queue that is empty says so', () async {
      rig.resolveTo(_action(VoiceAction.clearQueue));
      final result = await rig.chat.send('clear the queue');
      expect(result.reply, 'The queue is already empty.');
    });

    test('what is playing is answered from the player', () async {
      rig.player.startWith([
        trackModel(1, title: 'Munbe Vaa', artist: 'Rahman'),
      ]);
      rig.resolveTo(_action(VoiceAction.whatIsPlaying));
      var result = await rig.chat.send("what's playing");
      expect(result.reply, 'This is Munbe Vaa by Rahman.');
      expect(rig.reply.actions, isEmpty);
      expect(rig.backend.requests, isEmpty);

      rig.player.playing = false;
      result = await rig.chat.send('what song is this');
      expect(result.reply, 'Paused on Munbe Vaa by Rahman.');

      rig.player.queue = [];
      result = await rig.chat.send('what is this song');
      expect(result.reply, 'Nothing is playing.');
    });

    test(
      'a failed start is said, and the assistant is not told of it',
      () async {
        rig.resolveTo(songResolution());
        rig.player.failWith = StateError('no audio');
        final result = await rig.chat.send('play munbe vaa');

        expect(result.reply, "I couldn't play that.");
        expect(rig.reply.actions.single.ok, isFalse);
        expect(result.startedPlayback, isFalse);
        expect(result.undoId, isNull);

        // The next message to the assistant carries no failed action.
        rig.resolveTo(null);
        rig.backend.script = (_) => [
          const DeltaEvent('Hi.'),
          const DoneEvent(conversationId: 1, turns: 1),
        ];
        await rig.chat.send('hello');
        expect(rig.backend.requests.single.failedActions, isEmpty);
      },
    );
  });

  group('like and add to a playlist', () {
    test('like makes Liked Songs the first time and adds this track', () async {
      rig.player.startWith([trackModel(5, title: 'Munbe Vaa')]);
      rig.resolveTo(_action(VoiceAction.like, name: 'Liked Songs'));
      final result = await rig.chat.send('like this');

      expect(rig.log, ['POST /playlists', 'POST /playlists/9/tracks']);
      expect(result.reply, 'Added Munbe Vaa to Liked Songs.');
      expect(rig.reply.actions.single.label, 'Added to Liked Songs');
      expect(result.undoId, 'voice-1');
      expect(result.startedPlayback, isFalse);
      expect(rig.player.calls, isEmpty, reason: 'the player is not touched');
    });

    test('like adds to the Liked Songs that exists', () async {
      rig.player.startWith([trackModel(5)]);
      rig.resolveTo(
        _action(VoiceAction.like, name: 'Liked Songs', playlistId: 4),
      );
      await rig.chat.send('like this');
      expect(rig.log, ['GET /playlists/4/tracks', 'POST /playlists/4/tracks']);
    });

    test('Undo takes the like back, and the playlist made for it', () async {
      rig.player.startWith([trackModel(5)]);
      rig.resolveTo(_action(VoiceAction.like, name: 'Liked Songs'));
      await rig.chat.send('like this');
      rig.log.clear();

      await rig.chat.undo('voice-1');

      expect(rig.log, ['DELETE /playlists/9/tracks/5', 'DELETE /playlists/9']);
      expect(rig.reply.actions.single.undone, isTrue);
      expect(rig.state.undoableId, isNull);
    });

    test('Undo leaves a Liked Songs that was already there', () async {
      rig.player.startWith([trackModel(5)]);
      rig.resolveTo(
        _action(VoiceAction.like, name: 'Liked Songs', playlistId: 4),
      );
      await rig.chat.send('like this');
      rig.log.clear();

      await rig.chat.undo('voice-1');
      expect(rig.log, ['DELETE /playlists/4/tracks/5']);
    });

    test('a song already liked is said, with nothing to undo', () async {
      rig.player.startWith([trackModel(5, title: 'Munbe Vaa')]);
      rig.held[4] = [3, 5];
      rig.resolveTo(
        _action(VoiceAction.like, name: 'Liked Songs', playlistId: 4),
      );
      final result = await rig.chat.send('like this');

      expect(rig.log, ['GET /playlists/4/tracks']);
      expect(result.reply, 'Munbe Vaa is already in Liked Songs.');
      expect(result.undoId, isNull);
      expect(rig.state.undoableId, isNull);
    });

    test('a song already in the named playlist is not added again', () async {
      rig.player.startWith([trackModel(5, title: 'Munbe Vaa')]);
      rig.held[4] = [5];
      rig.resolveTo(
        _action(VoiceAction.addToPlaylist, name: 'Gym', playlistId: 4),
      );
      final result = await rig.chat.send('add this to gym');

      expect(rig.log, ['GET /playlists/4/tracks']);
      expect(result.reply, 'Munbe Vaa is already in Gym.');
      expect(result.undoId, isNull);
    });

    test(
      'nothing playing: there is nothing to like, and nothing is done',
      () async {
        rig.resolveTo(_action(VoiceAction.like, name: 'Liked Songs'));
        final result = await rig.chat.send('like this');
        expect(result.reply, 'Nothing is playing to like.');
        expect(rig.log, isEmpty);
        expect(result.undoId, isNull);
      },
    );

    test('add this to a playlist names the playlist', () async {
      rig.player.startWith([trackModel(5, title: 'Munbe Vaa')]);
      rig.resolveTo(
        _action(VoiceAction.addToPlaylist, name: 'Gym', playlistId: 4),
      );
      final result = await rig.chat.send('add this to gym');

      expect(rig.log, ['GET /playlists/4/tracks', 'POST /playlists/4/tracks']);
      expect(result.reply, 'Added Munbe Vaa to Gym.');
      expect(rig.reply.actions.single.label, 'Added to Gym');
    });

    test('a guessed playlist is said to be a guess', () async {
      rig.player.startWith([trackModel(5, title: 'Munbe Vaa')]);
      rig.resolveTo(
        _action(
          VoiceAction.addToPlaylist,
          name: 'Gym',
          playlistId: 4,
          confident: false,
        ),
      );
      final result = await rig.chat.send('add this to jim');
      expect(
        result.reply,
        'I think you meant the playlist Gym. Added Munbe Vaa to it.',
      );
    });

    test(
      'a playlist the server refuses is said, with nothing to undo',
      () async {
        rig.player.startWith([trackModel(5)]);
        rig.refusePlaylistChanges = true;
        rig.resolveTo(
          _action(VoiceAction.addToPlaylist, name: 'Gym', playlistId: 4),
        );
        final result = await rig.chat.send('add this to gym');

        expect(result.reply, "I couldn't add it to Gym.");
        expect(rig.reply.actions.single.ok, isFalse);
        expect(result.undoId, isNull);
        expect(rig.state.undoableId, isNull);
      },
    );

    test('an Undo that fails can be tried again', () async {
      rig.player.startWith([trackModel(5)]);
      rig.resolveTo(
        _action(VoiceAction.addToPlaylist, name: 'Gym', playlistId: 4),
      );
      await rig.chat.send('add this to gym');

      rig.refusePlaylistChanges = true;
      await rig.chat.undo('voice-1');
      expect(rig.reply.actions.single.undone, isFalse);
      expect(rig.state.undoableId, 'voice-1');

      rig.refusePlaylistChanges = false;
      await rig.chat.undo('voice-1');
      expect(rig.reply.actions.single.undone, isTrue);
    });

    test('only the latest change has an Undo', () async {
      rig.player.startWith([trackModel(1), trackModel(2)]);
      rig.resolveTo(songResolution());
      await rig.chat.send('play munbe vaa');
      rig.resolveTo(
        _action(VoiceAction.addToPlaylist, name: 'Gym', playlistId: 4),
      );
      await rig.chat.send('add this to gym');
      expect(rig.state.undoableId, 'voice-2');

      // Undoing the playlist change must not bring the first Undo back.
      await rig.chat.undo('voice-2');
      expect(rig.state.undoableId, isNull);
      expect(rig.queued, [7]);
    });
  });

  group('whether the sentence was said in voice mode', () {
    test('a typed sentence is asked about as typed', () async {
      rig.resolveTo(null);
      rig.backend.script = (_) => [
        const DeltaEvent('Ok.'),
        const DoneEvent(conversationId: 1, turns: 1),
      ];
      await rig.chat.send('hey mister minor');

      expect(rig.backend.resolved, ['hey mister minor']);
      expect(rig.backend.resolvedVoice, [false]);
    });

    test('a sentence said in voice mode is asked about as said', () async {
      rig.resolveTo(songResolution());
      await rig.chat.send('hey mister minor', voice: true);

      expect(rig.backend.resolved, ['hey mister minor']);
      expect(rig.backend.resolvedVoice, [true]);
      expect(rig.queued, [7]);
    });

    test('a retry after a failed voice turn is still voice', () async {
      rig.resolveTo(null);
      rig.backend.script = (_) => [
        const ErrorEvent(
          code: 'model_unavailable',
          message: 'Down.',
          retryable: true,
        ),
      ];
      await rig.chat.send('hey mister minor', voice: true);
      rig.backend.script = (_) => [
        const DeltaEvent('Ok.'),
        const DoneEvent(conversationId: 1, turns: 1),
      ];
      await rig.chat.retry();

      expect(rig.backend.resolvedVoice, [true, true]);
    });

    test('a retry after a failed typed turn is still typed', () async {
      rig.resolveTo(null);
      rig.backend.script = (_) => [
        const ErrorEvent(
          code: 'model_unavailable',
          message: 'Down.',
          retryable: true,
        ),
      ];
      await rig.chat.send('hey mister minor');
      rig.backend.script = (_) => [
        const DeltaEvent('Ok.'),
        const DoneEvent(conversationId: 1, turns: 1),
      ];
      await rig.chat.retry();

      expect(rig.backend.resolvedVoice, [false, false]);
    });
  });

  group('what is not a command', () {
    test('goes to the assistant, as it was said', () async {
      rig.resolveTo(null);
      rig.backend.script = (_) => [
        const DeltaEvent('Here is something calm.'),
        const DoneEvent(conversationId: 3, turns: 1),
      ];
      final result = await rig.chat.send('something to relax to');

      expect(rig.backend.resolved, ['something to relax to']);
      expect(rig.backend.requests.single.message, 'something to relax to');
      expect(result.end, TurnEnd.done);
      expect(rig.reply.text, 'Here is something calm.');
    });

    test('a local command never leaves the phone', () async {
      rig.player.startWith([trackModel(1)]);
      final result = await rig.chat.send('pause');
      expect(result.end, TurnEnd.local);
      expect(rig.backend.resolved, isEmpty);
      expect(rig.backend.requests, isEmpty);
    });

    for (final failure in <(String, Object)>[
      ('an old server without the route', const HttpStatusException(404)),
      ('a server with it switched off', const HttpStatusException(503)),
      ('a server that cannot be reached', NetworkException(Uri(path: '/'))),
      ('a server that is slow', ApiTimeoutException(Uri(path: '/'))),
      ('a mistake in the reader', StateError('boom')),
    ]) {
      test('${failure.$1} leaves the sentence to the assistant', () async {
        rig.backend.resolver = (_) => failure.$2;
        rig.backend.script = (_) => [
          const DeltaEvent('Ok.'),
          const DoneEvent(conversationId: 1, turns: 1),
        ];
        final result = await rig.chat.send('play munbe vaa');
        expect(result.end, TurnEnd.done);
        expect(rig.backend.requests.single.message, 'play munbe vaa');
      });
    }

    test('a reader that does not answer in time is given up on', () async {
      rig.backend.resolveGate = Completer<void>();
      rig.backend.script = (_) => [
        const DeltaEvent('Ok.'),
        const DoneEvent(conversationId: 1, turns: 1),
      ];
      final result = await rig.chat.send('play munbe vaa');

      expect(result.end, TurnEnd.done);
      expect(rig.backend.requests.single.message, 'play munbe vaa');
      // Late, it changes nothing.
      rig.backend.resolver = (_) => songResolution();
      rig.backend.resolveGate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(rig.queued, isEmpty);
    });
  });

  group('the chat while the server reads', () {
    test('a second message waits its turn', () async {
      rig.backend.resolveGate = Completer<void>();
      rig.resolveTo(songResolution());
      final first = rig.chat.send('play munbe vaa');
      await Future<void>.delayed(Duration.zero);

      expect(rig.state.busy, isTrue);
      expect((await rig.chat.send('and this')).end, TurnEnd.rejected);

      rig.backend.resolveGate!.complete();
      expect((await first).end, TurnEnd.command);
      expect(rig.state.busy, isFalse);
    });

    test('Stop while it reads does nothing to the player', () async {
      rig.backend.resolveGate = Completer<void>();
      rig.resolveTo(songResolution());
      final turn = rig.chat.send('play munbe vaa');
      await Future<void>.delayed(Duration.zero);

      rig.chat.cancel();
      rig.backend.resolveGate!.complete();

      expect((await turn).end, TurnEnd.canceled);
      expect(rig.queued, isEmpty);
      expect(rig.backend.requests, isEmpty);
      expect(rig.state.busy, isFalse);
    });

    test('the choice is announced before the music starts', () async {
      rig.resolveTo(songResolution());
      final said = <String>[];
      final release = Completer<void>();
      final turn = rig.chat.send(
        'play munbe vaa',
        onAnnounce: (line) async {
          said.add(line);
          expect(rig.player.calls, isEmpty, reason: 'not playing yet');
          await release.future;
          return true;
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(said, ['Playing Munbe Vaa by A. R. Rahman.']);
      expect(rig.queued, isEmpty, reason: 'waiting for the voice');
      expect(rig.reply.text, 'Playing Munbe Vaa by A. R. Rahman.');
      expect(rig.reply.finished, isFalse);

      release.complete();
      await turn;
      expect(rig.queued, [7]);
      expect(rig.reply.finished, isTrue);
    });

    test('Stop while the choice is being said does not start it', () async {
      rig.resolveTo(songResolution());
      final release = Completer<void>();
      final turn = rig.chat.send(
        'play munbe vaa',
        onAnnounce: (_) async {
          await release.future;
          return true;
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));

      rig.chat.cancel();
      release.complete();

      expect((await turn).end, TurnEnd.canceled);
      expect(rig.queued, isEmpty);
      expect(rig.state.busy, isFalse);
      expect(rig.reply.finished, isTrue);
    });
  });

  group('when the assistant cannot answer', () {
    Future<void> useUpDay(_Rig r) async {
      r.backend.script = (_) => [
        const ErrorEvent(
          code: 'quota_exhausted',
          message: "Today's free limit is used up.",
        ),
      ];
      await r.chat.send('tell me a story');
      expect(r.state.limit, isNotNull);
      r.backend.script = null;
      r.backend.requests.clear();
    }

    test('a command still works with the day used up', () async {
      await useUpDay(rig);
      rig.resolveTo(songResolution());
      final result = await rig.chat.send('play munbe vaa');
      expect(result.end, TurnEnd.command);
      expect(rig.queued, [7]);
    });

    test('anything else is refused with the reason, and not sent', () async {
      await useUpDay(rig);
      rig.resolveTo(null);
      final result = await rig.chat.send('something calm');
      expect(result.end, TurnEnd.failed);
      expect(result.error!.kind, ChatErrorKind.limit);
      expect(rig.backend.requests, isEmpty);
    });

    test('offline asks nobody', () async {
      rig.network.add(true);
      await Future<void>.delayed(Duration.zero);
      rig.resolveTo(songResolution());
      final result = await rig.chat.send('play munbe vaa');
      expect(result.end, TurnEnd.failed);
      expect(rig.backend.resolved, isEmpty);
    });
  });

  group('a slow assistant', () {
    test('that says nothing within the time is dropped with a message', () async {
      final turn = rig.chat.send('something calm');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Steps do not count as an answer.
      rig.backend.last.emit(
        const StatusEvent(step: 'tool', tool: 'search', text: 'Searching'),
      );
      final result = await turn;

      expect(result.end, TurnEnd.failed);
      expect(result.error!.code, 'assistant_slow');
      expect(result.error!.retryable, isTrue);
      expect(
        result.error!.message,
        'The assistant is taking too long. Try again, or ask for a song by name.',
      );
      expect(
        rig.backend.last.canceled,
        isTrue,
        reason: 'the request is dropped',
      );
      expect(rig.state.busy, isFalse);
      expect(rig.reply.error!.code, 'assistant_slow');
    });

    test('that has started is let finish', () async {
      final turn = rig.chat.send('something calm');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await rig.backend.last.say('Here is');
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await rig.backend.last.say(' something calm.');
      rig.backend.last.emit(const DoneEvent(conversationId: 2, turns: 1));
      await rig.backend.last.finish();
      final result = await turn;

      expect(result.end, TurnEnd.done);
      expect(rig.reply.text, 'Here is something calm.');
    });

    test(
      'that does not even take the request is dropped, and its late call too',
      () async {
        rig.backend.chatGate = Completer<void>();
        final result = await rig.chat.send('something calm');
        expect(result.error!.code, 'assistant_slow');

        rig.backend.chatGate!.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(rig.backend.last.canceled, isTrue);
      },
    );

    test('Try again asks it again', () async {
      final first = await rig.chat.send('something calm');
      expect(first.error!.code, 'assistant_slow');

      rig.backend.script = (_) => [
        const DeltaEvent('Here.'),
        const DoneEvent(conversationId: 1, turns: 1),
      ];
      final again = await rig.chat.retry();
      expect(again!.end, TurnEnd.done);
      expect(rig.reply.text, 'Here.');
    });
  });

  group('two or three songs are as near as each other', () {
    AssistantCard song(int id, String title, {String artist = 'Artist'}) =>
        AssistantCard(
          id: id,
          title: title,
          artist: artist,
          album: 'Album',
          seconds: 200,
        );

    Future<TurnResult> ask({
      List<AssistantCard>? songs,
      PlayMode mode = PlayMode.replace,
      bool voice = false,
    }) {
      rig.resolveTo(chooseResolution(songs: songs, mode: mode));
      return rig.chat.send('play netru', voice: voice);
    }

    test('are asked about, and none is played', () async {
      final result = await ask();

      expect(result.end, TurnEnd.songAsk);
      expect(
        result.reply,
        'Did you mean Netru Aval Irundhaal or Netru Illatha Maatram?',
      );
      expect(result.startedPlayback, isFalse);
      expect(rig.queued, isEmpty);
      expect(rig.player.playing, isFalse);
      expect(
        rig.backend.requests,
        isEmpty,
        reason: 'the assistant is not asked',
      );
      expect(rig.state.busy, isFalse);
      expect(rig.state.undoableId, isNull);
    });

    test(
      'are shown as the choice cards, with the question as the reply',
      () async {
        await ask();

        final reply = rig.reply;
        expect(reply.role, ChatRole.assistant);
        expect(
          reply.text,
          'Did you mean Netru Aval Irundhaal or Netru Illatha Maatram?',
        );
        expect(reply.finished, isTrue);
        final items = reply.choices!.items;
        expect([for (final c in items) c.card.id], [7, 8]);
        expect(items.every((c) => !c.album), isTrue);
        expect(reply.actions, isEmpty);
      },
    );

    test('three are read as a list', () async {
      final result = await ask(
        songs: [
          song(7, 'Nethu'),
          song(8, 'Netru Aval Irundhaal'),
          song(9, 'Netru Illatha Maatram'),
        ],
      );
      expect(
        result.reply,
        'Did you mean Nethu, Netru Aval Irundhaal or Netru Illatha Maatram?',
      );
    });

    test('are named by the title alone, without the note after it', () async {
      final result = await ask(
        songs: [
          song(7, 'Nethu (From "Jagame Thandhiram")'),
          song(8, 'Netru Aval Irundhaal - From "Maryan"'),
        ],
      );
      expect(result.reply, 'Did you mean Nethu or Netru Aval Irundhaal?');
      // The cards keep the full title.
      expect(
        rig.reply.choices!.items.first.card.title,
        'Nethu (From "Jagame Thandhiram")',
      );
    });

    test(
      'with one title by two artists, the artist tells them apart',
      () async {
        final result = await ask(
          songs: [
            song(7, 'Hello', artist: 'Adele'),
            song(8, 'Hello', artist: 'Lionel Richie'),
          ],
        );
        expect(
          result.reply,
          'Did you mean Hello by Adele or Hello by Lionel Richie?',
        );
      },
    );

    test('the second one is played, and the question is over', () async {
      await ask();
      final result = await rig.chat.send('the second one', voice: true);

      expect(result.end, TurnEnd.command);
      expect(result.startedPlayback, isTrue);
      expect(result.reply, 'Playing Netru Illatha Maatram by Artist.');
      expect(rig.queued, [8]);
      expect(rig.player.playing, isTrue);
      expect(rig.backend.resolved, [
        'play netru',
      ], reason: 'the answer stays on the phone');
      expect(rig.backend.requests, isEmpty);
      expect(
        rig.state.undoableId,
        'voice-2',
        reason: 'the question was voice-1',
      );

      final [asked, heard, played] = rig.state.messages.reversed
          .take(3)
          .toList()
          .reversed
          .toList();
      expect(asked.choices, isNotNull);
      expect(heard.text, 'the second one');
      expect(heard.voice, isTrue);
      expect(played.actions.single.label, 'Playing Netru Illatha Maatram');
    });

    test('a place or the words of a title picks one', () async {
      Future<List<int>> pick(String said) async {
        rig.player.queue = [];
        await ask(
          songs: [
            song(7, 'Netru Aval Irundhaal'),
            song(8, 'Netru Illatha Maatram'),
            song(9, 'Nethu (From "Jagame Thandhiram")'),
          ],
        );
        await rig.chat.send(said);
        return rig.queued;
      }

      expect(await pick('first'), [7]);
      expect(await pick('number two'), [8]);
      expect(await pick('the third one'), [9]);
      expect(await pick('last'), [9]);
      expect(await pick('2'), [8]);
      expect(await pick('netru illatha'), [8]);
      expect(await pick('Nethu'), [9]);
      expect(rig.backend.requests, isEmpty);
    });

    test(
      'a pick keeps how it was asked: play next goes after what plays',
      () async {
        rig.player.startWith([trackModel(1), trackModel(2)]);
        await ask(mode: PlayMode.next);
        final result = await rig.chat.send('the first one');

        expect(rig.queued, [1, 7, 2]);
        expect(result.reply, 'Netru Aval Irundhaal by Artist plays next.');
      },
    );

    test('a reply that fits two of them, or none, is not a pick', () async {
      rig.backend.script = (_) => [
        const DeltaEvent('Ok.'),
        const DoneEvent(conversationId: 1, turns: 1),
      ];
      await ask(
        songs: [
          song(7, 'Netru Aval Irundhaal'),
          song(8, 'Netru Illatha Maatram'),
        ],
      );
      rig.resolveTo(null);
      await rig.chat.send('netru');

      expect(rig.queued, isEmpty, reason: 'two songs have that word');
      expect(rig.backend.resolved, [
        'play netru',
        'netru',
      ], reason: 'it goes on as a new sentence');
    });

    test('none of these, no and cancel end the question', () async {
      for (final said in [
        'None of these',
        'neither',
        'no',
        'cancel',
        'never mind',
        'none',
      ]) {
        await ask();
        final result = await rig.chat.send(said);

        expect(result.end, TurnEnd.command, reason: said);
        expect(result.startedPlayback, isFalse, reason: said);
        expect(result.reply, 'Okay.', reason: said);
        expect(rig.queued, isEmpty, reason: said);
        expect(rig.reply.text, 'Okay.', reason: said);
      }
      expect(rig.backend.requests, isEmpty);
    });

    test(
      'a new request drops the question and is read as it always is',
      () async {
        await ask();
        rig.resolveTo(songResolution());
        final result = await rig.chat.send('play munbe vaa');

        expect(rig.backend.resolved, ['play netru', 'play munbe vaa']);
        expect(result.reply, 'Playing Munbe Vaa by A. R. Rahman.');
        expect(rig.queued, [7]);

        // The question is gone: this is no longer an answer to it.
        rig.resolveTo(null);
        await rig.chat.send('the second one');
        expect(rig.backend.resolved.last, 'the second one');
      },
    );

    test('a command on the phone drops the question too', () async {
      await ask();
      rig.player.startWith([trackModel(1), trackModel(2)]);
      final result = await rig.chat.send('pause');

      expect(result.end, TurnEnd.local);
      expect(rig.player.playing, isFalse);
      rig.resolveTo(null);
      await rig.chat.send('first');
      expect(rig.queued, [
        1,
        2,
      ], reason: 'the first was not an answer any more');
    });

    test('a question is answered once, and a new chat forgets it', () async {
      await ask();
      await rig.chat.send('first');
      expect(rig.queued, [7]);
      rig.player.queue = [];
      rig.resolveTo(null);
      await rig.chat.send('second');
      expect(rig.queued, isEmpty);

      await ask();
      rig.chat.newChat();
      await rig.chat.send('first');
      expect(rig.queued, isEmpty);
    });

    test('a tap on a card plays it and ends the question', () async {
      await ask();
      expect(rig.chat.asksWhichSong, isTrue);
      final cards = rig.reply.choices!.items;

      expect(await rig.chat.playCards([cards[1].card], 0), isTrue);
      expect(rig.queued, [8]);
      expect(rig.chat.asksWhichSong, isFalse);

      // "First" is no longer an answer to it.
      rig.resolveTo(null);
      await rig.chat.send('first');
      expect(rig.backend.resolved.last, 'first');
    });

    test('a failed start is said, as for any command', () async {
      await ask();
      rig.player.failWith = StateError('no audio');
      final result = await rig.chat.send('first');
      expect(result.reply, "I couldn't play that.");
      expect(result.startedPlayback, isFalse);
    });
  });
}
