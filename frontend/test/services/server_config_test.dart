import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/services/server_config.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/counting_client.dart';

Future<ProviderContainer> _container(
  Map<String, Object> prefsValues, {
  http.Client? client,
}) async {
  SharedPreferences.setMockInitialValues(prefsValues);
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      if (client != null) httpClientProvider.overrideWithValue(client),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  test('a fresh install has no server', () async {
    final c = await _container({});
    expect(c.read(serverUrlProvider), isNull);
  });

  test('a saved server is loaded at startup', () async {
    final c = await _container({serverUrlPrefsKey: 'http://192.168.1.10:8081'});
    expect(c.read(serverUrlProvider), Uri.parse('http://192.168.1.10:8081'));
  });

  test('a corrupt saved value is treated as no server', () async {
    final c = await _container({serverUrlPrefsKey: 'not a url!!'});
    expect(c.read(serverUrlProvider), isNull);
  });

  test('save persists the URL and updates listeners', () async {
    final c = await _container({});
    await c
        .read(serverUrlProvider.notifier)
        .save(Uri.parse('https://music.example.com'));
    expect(c.read(serverUrlProvider), Uri.parse('https://music.example.com'));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(serverUrlPrefsKey), 'https://music.example.com');
  });

  test('the API client and media URLs follow the saved server', () async {
    final c = await _container({
      serverUrlPrefsKey: 'http://192.168.1.10:8081',
    }, client: MockClient((_) async => http.Response('[]', 200)));
    expect(
      c.read(apiClientProvider).baseUrl.toString(),
      'http://192.168.1.10:8081',
    );
    expect(
      c.read(mediaUrlsProvider).stream(1).toString(),
      'http://192.168.1.10:8081/tracks/1/stream?quality=original',
    );

    await c
        .read(serverUrlProvider.notifier)
        .save(Uri.parse('http://10.0.0.2:8081'));
    expect(
      c.read(apiClientProvider).baseUrl.toString(),
      'http://10.0.0.2:8081',
    );
    expect(
      c.read(mediaUrlsProvider).art(1).toString(),
      'http://10.0.0.2:8081/tracks/1/art',
    );
  });

  test('changing servers keeps the same HTTP client', () async {
    final c = await _container({serverUrlPrefsKey: 'http://192.168.1.10:8081'});
    final before = c.read(httpClientProvider);
    await c
        .read(serverUrlProvider.notifier)
        .save(Uri.parse('http://10.0.0.2:8081'));
    expect(identical(c.read(httpClientProvider), before), isTrue);
  });

  test('20 sequential repository calls reuse one HTTP client', () async {
    final inner = CountingClient(
      MockClient((req) async {
        if (req.url.path == '/playlists') {
          return http.Response(
            jsonEncode([
              {'id': 1, 'name': 'A', 'track_count': 0},
            ]),
            200,
          );
        }
        return http.Response('[]', 200);
      }),
    );
    final c = await _container({
      serverUrlPrefsKey: 'http://192.168.1.10:8081',
    }, client: inner);
    final library = c.read(libraryRepositoryProvider);
    final playlists = c.read(playlistRepositoryProvider);
    for (var i = 0; i < 10; i++) {
      await library.shuffledTracks(limit: 5);
      await playlists.playlists();
    }
    expect(inner.sent, hasLength(20));
    expect(inner.closeCount, 0);
  });

  test(
    'the default HTTP client is created once and closed on dispose',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      final first = container.read(httpClientProvider);
      expect(identical(container.read(httpClientProvider), first), isTrue);
      container.dispose();
      await expectLater(
        first.get(Uri.parse('http://127.0.0.1:1/')),
        throwsA(
          isA<http.ClientException>().having(
            (e) => e.message,
            'message',
            contains('Client is already closed'),
          ),
        ),
      );
    },
  );
}
