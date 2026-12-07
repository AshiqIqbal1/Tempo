import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/backend.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/voice_command.dart';

Map<String, Object?> _song({Map<String, Object?> more = const {}}) => {
  'match': true,
  'action': 'play_song',
  'confident': true,
  'confidence': 100,
  'runner_up': 0,
  'name': 'Munbe Vaa',
  'subtitle': 'A. R. Rahman',
  'mode': 'replace',
  'tracks': [
    {
      'id': 7,
      'title': 'Munbe Vaa',
      'artist': 'A. R. Rahman',
      'album': 'Sillunu Oru Kaadhal',
      'year': 2006,
      'seconds': 300,
    },
  ],
  'total': 1,
  ...more,
};

void main() {
  group('reading the server answer', () {
    test('a song', () {
      final r = VoiceResolution.tryParse(_song())!;
      expect(r.action, VoiceAction.playSong);
      expect(r.confident, isTrue);
      expect(r.confidence, 100);
      expect(r.runnerUp, 0);
      expect(r.name, 'Munbe Vaa');
      expect(r.subtitle, 'A. R. Rahman');
      expect(r.mode, PlayMode.replace);
      expect(r.shuffle, isFalse);
      expect(r.tracks.single.id, 7);
      expect(r.tracks.single.title, 'Munbe Vaa');
      expect(r.total, 1);
      expect(r.playlistId, 0);
    });

    test('a guess, with the score of the runner-up', () {
      final r = VoiceResolution.tryParse(
        _song(more: {'confident': false, 'confidence': 72, 'runner_up': 70}),
      )!;
      expect(r.confident, isFalse);
      expect(r.confidence, 72);
      expect(r.runnerUp, 70);
    });

    test('every action the server has, by its name', () {
      const names = {
        'play_song': VoiceAction.playSong,
        'play_album': VoiceAction.playAlbum,
        'play_artist': VoiceAction.playArtist,
        'play_playlist': VoiceAction.playPlaylist,
        'play_next': VoiceAction.playNext,
        'add_to_queue': VoiceAction.addToQueue,
        'clear_queue': VoiceAction.clearQueue,
        'like': VoiceAction.like,
        'add_to_playlist': VoiceAction.addToPlaylist,
        'what_is_playing': VoiceAction.whatIsPlaying,
        'choose_song': VoiceAction.chooseSong,
      };
      expect(VoiceAction.values.length, names.length);
      names.forEach((name, action) {
        expect(VoiceAction.byServerName(name), action);
        expect(action.serverName, name);
      });
    });

    test('a question about which song, with the songs to pick from', () {
      Map<String, Object?> card(int id, String title) => {
        'id': id,
        'title': title,
        'artist': 'A. R. Rahman',
        'album': 'Album',
        'seconds': 200,
      };
      final r = VoiceResolution.tryParse({
        'match': true,
        'action': 'choose_song',
        'confident': false,
        'confidence': 85,
        'runner_up': 84,
        'mode': 'next',
        'tracks': [
          card(7, 'Netru Aval Irundhaal'),
          card(8, 'Netru Illatha Maatram'),
        ],
        'total': 2,
      })!;
      expect(r.action, VoiceAction.chooseSong);
      expect(r.confident, isFalse);
      expect(r.mode, PlayMode.next);
      expect([for (final t in r.tracks) t.id], [7, 8]);
      // It is a question, not tracks to start.
      expect(r.action.hasTracks, isFalse);
    });

    test('a question needs two songs, or it is left to the assistant', () {
      final one = {
        'match': true,
        'action': 'choose_song',
        'confident': false,
        'tracks': [
          {
            'id': 7,
            'title': 'Netru Aval Irundhaal',
            'artist': 'A',
            'album': 'B',
          },
        ],
      };
      expect(VoiceResolution.tryParse(one), isNull);
      expect(VoiceResolution.tryParse({...one, 'tracks': <Object>[]}), isNull);
    });

    test('modes, shuffle and the playlist', () {
      var r = VoiceResolution.tryParse(
        _song(more: {'action': 'play_next', 'mode': 'next'}),
      )!;
      expect(r.mode, PlayMode.next);
      r = VoiceResolution.tryParse(
        _song(more: {'action': 'add_to_queue', 'mode': 'append'}),
      )!;
      expect(r.mode, PlayMode.append);
      r = VoiceResolution.tryParse(
        _song(
          more: {'action': 'play_playlist', 'shuffle': true, 'playlist_id': 4},
        ),
      )!;
      expect(r.shuffle, isTrue);
      expect(r.playlistId, 4);
    });

    test('answers that need nothing but the action', () {
      for (final name in ['clear_queue', 'what_is_playing', 'like']) {
        final r = VoiceResolution.tryParse({
          'match': true,
          'action': name,
          'confident': true,
          'confidence': 100,
          'runner_up': 0,
        })!;
        expect(r.action.serverName, name);
        expect(r.tracks, isEmpty);
      }
      final add = VoiceResolution.tryParse({
        'match': true,
        'action': 'add_to_playlist',
        'confident': true,
        'name': 'Gym',
        'playlist_id': 4,
      })!;
      expect(add.playlistId, 4);
    });

    test('scores are kept between 0 and 100', () {
      final r = VoiceResolution.tryParse(
        _song(more: {'confidence': 900, 'runner_up': -5}),
      )!;
      expect(r.confidence, 100);
      expect(r.runnerUp, 0);
    });

    test('no match, as the server says it', () {
      expect(
        VoiceResolution.tryParse({
          'match': false,
          'confident': false,
          'confidence': 0,
          'runner_up': 0,
        }),
        isNull,
      );
    });

    test('an answer that cannot be done is left to the assistant', () {
      final unusable = <String, Object?>{
        'not an object': null,
        'an action from a newer server': _song(
          more: {'action': 'play_podcast'},
        ),
        'no action': _song(more: {'action': null}),
        'a play without tracks': _song(more: {'tracks': <Object?>[]}),
        'a play with only unreadable tracks': _song(
          more: {
            'tracks': [
              {'title': 'no id'},
              'nonsense',
            ],
          },
        ),
        'an add without a playlist': {
          'match': true,
          'action': 'add_to_playlist',
          'confident': true,
          'name': 'Gym',
        },
        'match that is not a yes': _song(more: {'match': 'yes'}),
      };
      unusable.forEach((why, json) {
        expect(VoiceResolution.tryParse(json), isNull, reason: why);
      });
      expect(VoiceResolution.tryParse('play'), isNull);
      expect(VoiceResolution.tryParse([_song()]), isNull);
    });
  });

  group('asking the server', () {
    late List<http.Request> sent;
    late AssistantApi api;

    AssistantApi apiAnswering(http.Response Function(http.Request) answer) {
      sent = [];
      return AssistantApi(
        ApiClient(
          baseUrl: Uri.parse('http://tempo.test:8081'),
          httpClient: MockClient((request) async {
            sent.add(request);
            return answer(request);
          }),
        ),
      );
    }

    http.Response json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

    test('posts the sentence, and nothing else, to the resolver', () async {
      api = apiAnswering((_) => json(_song()));
      final r = await api.resolveVoice('play munbe vaa');

      expect(sent.single.method, 'POST');
      expect(sent.single.url.path, '/api/v1/voice/resolve');
      expect(jsonDecode(sent.single.body), {'text': 'play munbe vaa'});
      expect(r!.name, 'Munbe Vaa');
    });

    test('a sentence said in voice mode says so', () async {
      api = apiAnswering((_) => json(_song()));
      await api.resolveVoice('hey mister minor', voice: true);

      expect(sent.single.url.path, '/api/v1/voice/resolve');
      expect(jsonDecode(sent.single.body), {
        'text': 'hey mister minor',
        'voice': true,
      });
    });

    test('voice off is left out, not sent as false', () async {
      api = apiAnswering((_) => json(_song()));
      await api.resolveVoice('hey mister minor', voice: false);

      final body = jsonDecode(sent.single.body) as Map<String, dynamic>;
      expect(body, {'text': 'hey mister minor'});
      expect(body.containsKey('voice'), isFalse);
    });

    test('no match is null, not an error', () async {
      api = apiAnswering(
        (_) => json({
          'match': false,
          'confident': false,
          'confidence': 0,
          'runner_up': 0,
        }),
      );
      expect(await api.resolveVoice('tell me a joke'), isNull);
    });

    test('a refusal is thrown, for the chat to pass over', () async {
      api = apiAnswering(
        (_) => json({
          'error': {'code': 'voice_unavailable', 'message': 'Off.'},
        }, 503),
      );
      await expectLater(
        api.resolveVoice('play munbe vaa'),
        throwsA(
          isA<HttpStatusException>()
              .having((e) => e.statusCode, 'status', 503)
              .having((e) => e.code, 'code', 'voice_unavailable'),
        ),
      );
    });
  });
}
