import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/data/playlist_repository.dart';
import 'package:tempo/src/models/smart_rules.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _base = Uri.parse('http://tempo.test:8081');

http.Response _json(Object? body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

/// A repository over [handler], and the requests it made.
(PlaylistRepository, List<http.Request>) _repo(MockClientHandler handler) {
  final seen = <http.Request>[];
  final api = ApiClient(
    httpClient: MockClient((req) {
      seen.add(req);
      return handler(req);
    }),
    baseUrl: _base,
  );
  return (PlaylistRepository(api), seen);
}

void main() {
  group('smartPlaylists', () {
    test('keeps the smart ones, in the order the server sent them', () async {
      final (repo, seen) = _repo(
        (_) async => _json({
          'items': [
            {
              'id': -1,
              'name': 'Recently added',
              'track_count': 100,
              'smart': true,
              'builtin': true,
            },
            {'id': 3, 'name': 'Gym', 'track_count': 12},
            {
              'id': 8,
              'name': '90s rock',
              'track_count': 31,
              'smart': true,
              'rules': {'genre': 'rock'},
            },
          ],
          'next': null,
        }),
      );
      final lists = await repo.smartPlaylists();
      expect(lists.map((p) => p.id), [-1, 8]);
      expect(seen.single.url.path, '/api/v1/playlists');
      expect(seen.single.url.queryParameters['limit'], '500');
    });

    test('follows the next cursor to the end', () async {
      final (repo, seen) = _repo((req) async {
        final after = req.url.queryParameters['after'];
        if (after == null) {
          return _json({
            'items': [
              {'id': -1, 'name': 'A', 'smart': true, 'builtin': true},
            ],
            'next': 'c1',
          });
        }
        return _json({
          'items': [
            {'id': -2, 'name': 'B', 'smart': true, 'builtin': true},
          ],
          'next': null,
        });
      });
      final lists = await repo.smartPlaylists();
      expect(lists.map((p) => p.id), [-1, -2]);
      expect(seen.last.url.queryParameters['after'], 'c1');
    });

    test('an older server without the route has no smart playlists', () async {
      final (repo, _) = _repo((_) async => http.Response('not found', 404));
      expect(await repo.smartPlaylists(), isEmpty);
    });

    test('any other failure is thrown', () async {
      final (repo, _) = _repo(
        (_) async => _json({
          'error': {'code': 'internal', 'message': 'Something broke.'},
        }, 500),
      );
      await expectLater(
        repo.smartPlaylists(),
        throwsA(isA<HttpStatusException>()),
      );
    });
  });

  group('smartTracks', () {
    test('asks for a page after a cursor and returns the next one', () async {
      final (repo, seen) = _repo(
        (_) async => _json({
          'items': [
            {'id': 4, 'title': 'Song'},
          ],
          'next': 'c2',
        }),
      );
      final page = await repo.smartTracks(-1, after: 'c1', limit: 20);
      expect(page.tracks.map((t) => t.id), [4]);
      expect(page.next, 'c2');
      final url = seen.single.url;
      expect(url.path, '/api/v1/playlists/-1/tracks');
      expect(url.queryParameters, {'limit': '20', 'after': 'c1'});
    });

    test('the first page sends no cursor, the last page has no next', () async {
      final (repo, seen) = _repo(
        (_) async => _json({
          'items': [
            {'id': 4},
          ],
          'next': null,
        }),
      );
      final page = await repo.smartTracks(8, limit: 20);
      expect(page.next, isNull);
      expect(seen.single.url.queryParameters, {'limit': '20'});
    });

    test('an empty next cursor is the end too', () async {
      final (repo, _) = _repo(
        (_) async => _json({'items': <Object>[], 'next': ''}),
      );
      expect((await repo.smartTracks(8, limit: 20)).next, isNull);
    });
  });

  group('previewSmart', () {
    test('posts the rules and returns the count', () async {
      final (repo, seen) = _repo((_) async => _json({'count': 12}));
      final n = await repo.previewSmart(const SmartRules(genre: 'rock'));
      expect(n, 12);
      final req = seen.single;
      expect(req.method, 'POST');
      expect(req.url.path, '/api/v1/smart-playlists/preview');
      expect(jsonDecode(req.body), {
        'rules': {'genre': 'rock'},
      });
    });

    test('empty rules are still sent, as an empty object', () async {
      final (repo, seen) = _repo((_) async => _json({'count': 40}));
      expect(await repo.previewSmart(const SmartRules()), 40);
      expect(jsonDecode(seen.single.body), {'rules': <String, Object?>{}});
    });

    test('a count the server did not send is a bad response', () async {
      final (repo, _) = _repo((_) async => _json({'nope': 1}));
      await expectLater(
        repo.previewSmart(const SmartRules()),
        throwsA(isA<BadResponseException>()),
      );
    });
  });

  group('createSmart and updateSmart', () {
    test('create posts the name and rules and returns the playlist', () async {
      final (repo, seen) = _repo(
        (_) async => _json({
          'id': 9,
          'name': '90s rock',
          'track_count': 3,
          'smart': true,
          'rules': {'genre': 'rock'},
        }, 201),
      );
      final made = await repo.createSmart(
        '90s rock',
        const SmartRules(genre: 'rock'),
      );
      expect(made!.id, 9);
      expect(made.smart, isTrue);
      final req = seen.single;
      expect(req.method, 'POST');
      expect(req.url.path, '/api/v1/smart-playlists');
      expect(jsonDecode(req.body), {
        'name': '90s rock',
        'rules': {'genre': 'rock'},
      });
    });

    test('update patches the name and rules of one playlist', () async {
      final (repo, seen) = _repo(
        (_) async => _json({
          'id': 9,
          'name': 'Rock',
          'track_count': 5,
          'smart': true,
          'rules': {'genre': 'rock'},
        }),
      );
      final changed = await repo.updateSmart(
        9,
        'Rock',
        const SmartRules(genre: 'rock'),
      );
      expect(changed!.name, 'Rock');
      final req = seen.single;
      expect(req.method, 'PATCH');
      expect(req.url.path, '/api/v1/smart-playlists/9');
      expect(jsonDecode(req.body), {
        'name': 'Rock',
        'rules': {'genre': 'rock'},
      });
    });

    test('the server message of a refusal reaches the caller', () async {
      final (repo, _) = _repo(
        (_) async => _json({
          'error': {
            'code': 'bad_request',
            'message': 'The limit rule must be between 0 and 5000.',
          },
        }, 400),
      );
      await expectLater(
        repo.createSmart('x', const SmartRules(limit: 9999)),
        throwsA(
          isA<HttpStatusException>().having(
            (e) => e.message,
            'message',
            'The limit rule must be between 0 and 5000.',
          ),
        ),
      );
    });
  });

  test('deleteSmart removes it through the v1 playlist route', () async {
    final (repo, seen) = _repo((_) async => _json({'ok': true}));
    await repo.deleteSmart(9);
    expect(seen.single.method, 'DELETE');
    expect(seen.single.url.path, '/api/v1/playlists/9');
  });
}
