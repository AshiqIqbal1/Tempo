import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/sse.dart';

AssistantEvent? _parse(String event, Object? data) => parseAssistantEvent(
  SseFrame(event, data is String ? data : jsonEncode(data)),
);

Map<String, Object?> _card(int id, {String album = 'Album'}) => {
  'id': id,
  'title': 'Song $id',
  'artist': 'Artist',
  'album': album,
  'year': 1999,
  'seconds': 201,
};

void main() {
  group('parseAssistantEvent', () {
    test('status', () {
      final e = _parse('status', {
        'step': 'tool',
        'tool': 'search_library',
        'text': 'Searching your library',
      });
      expect(
        e,
        isA<StatusEvent>()
            .having((s) => s.step, 'step', 'tool')
            .having((s) => s.tool, 'tool', 'search_library')
            .having((s) => s.text, 'text', 'Searching your library'),
      );
    });

    test('delta keeps its text exactly, spaces included', () {
      final e = _parse('delta', {'text': ' and then '});
      expect(e, isA<DeltaEvent>().having((d) => d.text, 'text', ' and then '));
    });

    test('an empty delta is nothing', () {
      expect(_parse('delta', {'text': ''}), isNull);
    });

    test('cards', () {
      final e = _parse('cards', {
        'kind': 'results',
        'items': [_card(1), _card(2)],
        'total': 7,
      });
      expect(e, isA<CardsEvent>());
      final cards = e! as CardsEvent;
      expect(cards.kind, CardsKind.results);
      expect(cards.total, 7);
      expect(cards.items.map((c) => c.id), [1, 2]);
      expect(cards.items.first.title, 'Song 1');
      expect(cards.items.first.seconds, 201);
      expect(cards.items.first.year, 1999);
    });

    test('a card with no usable id is dropped and the rest are kept', () {
      final e =
          _parse('cards', {
                'kind': 'played',
                'items': [
                  {'title': 'no id'},
                  _card(5),
                ],
                'total': 2,
              })!
              as CardsEvent;
      expect(e.kind, CardsKind.played);
      expect(e.items.map((c) => c.id), [5]);
    });

    test('a card turns into a track the player can load', () {
      final cards =
          (_parse('cards', {
                    'kind': 'results',
                    'items': [_card(9)],
                    'total': 1,
                  })!
                  as CardsEvent)
              .items;
      final track = cards.single.toTrack();
      expect(track.id, 9);
      expect(track.title, 'Song 9');
      expect(track.artist, 'Artist');
      expect(track.album, 'Album');
      expect(track.duration, 201);
    });

    group('choices', () {
      Map<String, Object?> choice(
        int id, {
        String kind = 'track',
        String? reason = 'You played it last',
        List<Object?>? tracks,
      }) => {..._card(id), 'kind': kind, 'reason': ?reason, 'tracks': ?tracks};

      ChoicesEvent parse(Object? data) =>
          _parse('choices', data)! as ChoicesEvent;

      test('a song and an album, each with its reason', () {
        final e = parse({
          'question': 'Which Kun Faya Kun did you mean?',
          'items': [
            choice(1),
            choice(
              2,
              kind: 'album',
              reason: 'The whole album',
              tracks: [_card(2), _card(3), _card(4)],
            ),
          ],
        });
        expect(e.question, 'Which Kun Faya Kun did you mean?');
        expect(e.items, hasLength(2));

        final song = e.items[0];
        expect(song.album, isFalse);
        expect(song.card.id, 1);
        expect(song.card.title, 'Song 1');
        expect(song.card.seconds, 201);
        expect(song.reason, 'You played it last');
        expect(song.tracks, isEmpty);
        expect(song.playable.map((c) => c.id), [1]);

        final album = e.items[1];
        expect(album.album, isTrue);
        expect(album.card.id, 2, reason: 'the first song, for the cover');
        expect(album.reason, 'The whole album');
        expect(album.tracks.map((c) => c.id), [2, 3, 4]);
        expect(album.playable.map((c) => c.id), [2, 3, 4]);
      });

      test('an album that sent no songs plays its first one', () {
        final e = parse({
          'items': [choice(2, kind: 'album'), choice(3)],
        });
        expect(e.items.first.album, isTrue);
        expect(e.items.first.tracks, isEmpty);
        expect(e.items.first.playable.map((c) => c.id), [2]);
      });

      test('a song that came with songs still plays as one', () {
        final e = parse({
          'items': [
            choice(1, tracks: [_card(1), _card(2)]),
            choice(5),
          ],
        });
        expect(e.items.first.album, isFalse);
        expect(e.items.first.playable.map((c) => c.id), [1]);
      });

      test('a reason is trimmed, and may be left out', () {
        final e = parse({
          'items': [
            choice(1, reason: '  Most played  '),
            choice(2, reason: null),
          ],
        });
        expect(e.items[0].reason, 'Most played');
        expect(e.items[1].reason, '');
      });

      test('the question may be left out', () {
        final e = parse({
          'items': [choice(1), choice(2)],
        });
        expect(e.question, '');
      });

      test('an empty list of items is dropped', () {
        expect(_parse('choices', {'question': 'Which?', 'items': []}), isNull);
        expect(_parse('choices', {'question': 'Which?'}), isNull);
        expect(_parse('choices', {'items': 'nope'}), isNull);
      });

      test('items that all fail leave nothing, so the event is dropped', () {
        expect(
          _parse('choices', {
            'items': [
              {'title': 'no id'},
              'a string',
              null,
            ],
          }),
          isNull,
        );
      });

      test('a bad item is skipped and the rest are kept', () {
        final e = parse({
          'items': [
            {'title': 'no id'},
            choice(5),
            7,
            choice(6, kind: 'album', tracks: [_card(6)]),
          ],
        });
        expect(e.items.map((c) => c.card.id), [5, 6]);
        expect(e.items.last.album, isTrue);
      });

      test('a bad song inside an album is skipped', () {
        final e = parse({
          'items': [
            choice(
              2,
              kind: 'album',
              tracks: [
                {'title': 'no id'},
                _card(2),
                _card(3),
              ],
            ),
            choice(9),
          ],
        });
        expect(e.items.first.tracks.map((c) => c.id), [2, 3]);
      });

      test('broken JSON is skipped', () {
        expect(_parse('choices', '{not json'), isNull);
        expect(_parse('choices', '[1]'), isNull);
      });
    });

    group('missing', () {
      MissingEvent parse(Object? data) =>
          _parse('missing', data)! as MissingEvent;

      test('with the nearest songs the library has', () {
        final e = parse({
          'query': 'Kun Faya Kun',
          'closest': [_card(1), _card(2)],
        });
        expect(e.query, 'Kun Faya Kun');
        expect(e.closest.map((c) => c.id), [1, 2]);
        expect(e.closest.first.artist, 'Artist');
      });

      test('with nothing close, closest is empty', () {
        expect(
          parse({'query': 'Kun Faya Kun', 'closest': []}).closest,
          isEmpty,
        );
        final left = parse({'query': 'Kun Faya Kun'});
        expect(left.query, 'Kun Faya Kun');
        expect(left.closest, isEmpty);
      });

      test('a song with no usable id is skipped and the rest are kept', () {
        final e = parse({
          'query': 'x',
          'closest': [
            {'title': 'no id'},
            _card(3),
          ],
        });
        expect(e.closest.map((c) => c.id), [3]);
      });

      test('closest that is not a list is nothing', () {
        expect(parse({'query': 'x', 'closest': 'nope'}).closest, isEmpty);
      });

      test('with no query it still arrives, with empty words', () {
        expect(
          parse({
            'closest': [_card(1)],
          }).query,
          '',
        );
      });

      test('broken JSON is skipped', () {
        expect(_parse('missing', '{not json'), isNull);
        expect(_parse('missing', 'null'), isNull);
      });
    });

    test('play action', () {
      final e = _parse('action', {
        'action_id': 'a1',
        'type': 'play',
        'track_ids': [3, 4],
        'tracks': [_card(3), _card(4)],
        'mode': 'next',
        'shuffle': true,
      });
      expect(e, isA<PlayAction>());
      final play = e! as PlayAction;
      expect(play.actionId, 'a1');
      expect(play.tracks.map((c) => c.id), [3, 4]);
      expect(play.mode, PlayMode.next);
      expect(play.shuffle, isTrue);
    });

    test('play action defaults to replace and no shuffle', () {
      final play =
          _parse('action', {
                'action_id': 'a2',
                'type': 'play',
                'track_ids': [3],
                'tracks': [_card(3)],
              })!
              as PlayAction;
      expect(play.mode, PlayMode.replace);
      expect(play.shuffle, isFalse);
    });

    test('control action with and without a value', () {
      final pause =
          _parse('action', {
                'action_id': 'c1',
                'type': 'control',
                'action': 'pause',
              })!
              as ControlAction;
      expect(pause.kind, ControlKind.pause);
      expect(pause.value, isNull);

      final seek =
          _parse('action', {
                'action_id': 'c2',
                'type': 'control',
                'action': 'seek',
                'value': 42.5,
              })!
              as ControlAction;
      expect(seek.kind, ControlKind.seek);
      expect(seek.value, 42.5);
    });

    test('every control the server can send is known', () {
      const names = {
        'pause': ControlKind.pause,
        'resume': ControlKind.resume,
        'next': ControlKind.next,
        'previous': ControlKind.previous,
        'stop': ControlKind.stop,
        'seek': ControlKind.seek,
        'volume_up': ControlKind.volumeUp,
        'volume_down': ControlKind.volumeDown,
        'set_volume': ControlKind.setVolume,
        'shuffle_on': ControlKind.shuffleOn,
        'shuffle_off': ControlKind.shuffleOff,
        'repeat_off': ControlKind.repeatOff,
        'repeat_all': ControlKind.repeatAll,
        'repeat_one': ControlKind.repeatOne,
      };
      names.forEach((name, kind) {
        final e =
            _parse('action', {
                  'action_id': 'x',
                  'type': 'control',
                  'action': name,
                })!
                as ControlAction;
        expect(e.kind, kind, reason: name);
      });
    });

    test('an action the app does not know is kept so it can be reported', () {
      final e = _parse('action', {'action_id': 'u1', 'type': 'teleport'});
      expect(
        e,
        isA<UnknownAction>()
            .having((a) => a.actionId, 'id', 'u1')
            .having((a) => a.type, 'type', 'teleport'),
      );
      final badControl = _parse('action', {
        'action_id': 'u2',
        'type': 'control',
        'action': 'warp',
      });
      expect(badControl, isA<UnknownAction>());
    });

    test(
      'an action with no id is ignored, since it cannot be deduplicated',
      () {
        expect(
          _parse('action', {'type': 'control', 'action': 'pause'}),
          isNull,
        );
      },
    );

    test('confirm', () {
      final e = _parse('confirm', {
        'draft_id': 'd1',
        'name': 'Rock mix',
        'description': 'Loud ones',
        'track_ids': [1, 2],
        'tracks': [_card(1), _card(2)],
        'count': 2,
      });
      expect(e, isA<ConfirmEvent>());
      final c = e! as ConfirmEvent;
      expect(c.draftId, 'd1');
      expect(c.name, 'Rock mix');
      expect(c.description, 'Loud ones');
      expect(c.count, 2);
      expect(c.tracks.map((t) => t.id), [1, 2]);
    });

    test('done', () {
      final e = _parse('done', {
        'conversation_id': 12,
        'turns': 3,
        'usage': {'input_tokens': 10, 'output_tokens': 4},
      });
      expect(
        e,
        isA<DoneEvent>()
            .having((d) => d.conversationId, 'conversation', 12)
            .having((d) => d.turns, 'turns', 3),
      );
    });

    test('error with a reset time', () {
      final e = _parse('error', {
        'code': 'quota_exhausted',
        'message': 'Used up.',
        'retryable': false,
        'retry_after_seconds': 3600,
        'reset_at': '2026-12-05T08:00:00Z',
      });
      expect(e, isA<ErrorEvent>());
      final err = e! as ErrorEvent;
      expect(err.code, 'quota_exhausted');
      expect(err.message, 'Used up.');
      expect(err.retryable, isFalse);
      expect(err.retryAfter, const Duration(hours: 1));
      expect(err.resetAt, DateTime.utc(2026, 12, 5, 8));
    });

    test('an error with nothing in it still says something', () {
      final err = _parse('error', <String, Object?>{})! as ErrorEvent;
      expect(err.code, 'error');
      expect(err.message, isNotEmpty);
      expect(err.retryable, isFalse);
    });

    test('unknown events and broken JSON are skipped', () {
      expect(_parse('heartbeat', {'x': 1}), isNull);
      expect(_parse('delta', '{not json'), isNull);
      expect(_parse('cards', '[1,2]'), isNull);
      expect(_parse('done', 'null'), isNull);
    });
  });

  group('assistantEvents', () {
    test('turns a byte stream into events', () async {
      const text =
          'event: status\ndata: {"step":"thinking","text":"Thinking"}\n\n'
          'event: delta\ndata: {"text":"Hi"}\n\n'
          'event: mystery\ndata: {}\n\n'
          'event: done\ndata: {"conversation_id":1,"turns":1}\n\n';
      final events = await assistantEvents(
        Stream.fromIterable([utf8.encode(text)]),
      ).toList();
      expect(events.map((e) => e.runtimeType), [
        StatusEvent,
        DeltaEvent,
        DoneEvent,
      ]);
    });

    test('carries a choice and a missing song through the stream', () async {
      final text =
          'event: delta\ndata: {"text":"Which one?"}\n\n'
          'event: choices\ndata: ${jsonEncode({
            'question': 'Which?',
            'items': [_card(1), _card(2)],
          })}\n\n'
          'event: choices\ndata: {"items":[]}\n\n'
          'event: missing\ndata: {"query":"x"}\n\n'
          'event: done\ndata: {"conversation_id":1,"turns":1}\n\n';
      final events = await assistantEvents(
        Stream.fromIterable([utf8.encode(text)]),
      ).toList();
      expect(events.map((e) => e.runtimeType), [
        DeltaEvent,
        ChoicesEvent,
        MissingEvent,
        DoneEvent,
      ]);
    });
  });
}
