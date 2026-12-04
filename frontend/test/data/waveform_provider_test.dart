import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/api/api_client.dart';
import 'package:frontend/src/api/api_exception.dart';
import 'package:frontend/src/data/library_repository.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/models/waveform.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _server = Uri.parse('http://tempo.test:8081');

http.Response _json(Object? body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, Object?> _readyBody() => {
  'status': 'ready',
  'peaks': List.generate(120, (i) => i % 256),
};

ProviderContainer _container(
  http.Client client, {
  Duration interval = Duration.zero,
  int attempts = 60,
}) {
  final c = ProviderContainer(
    overrides: [
      httpClientProvider.overrideWithValue(client),
      waveformPollIntervalProvider.overrideWithValue(interval),
      waveformPollAttemptsProvider.overrideWithValue(attempts),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

/// Reads the waveform the way the full player does: it watches the provider,
/// so the provider lives while the loop waits between asks.
Future<Waveform> _load(ProviderContainer c, ({Uri server, int trackId}) key) {
  c.listen(trackWaveformProvider(key), (_, _) {});
  return c.read(trackWaveformProvider(key).future);
}

void main() {
  group('LibraryRepository.waveform', () {
    test('asks the versioned route for the track', () async {
      late Uri asked;
      final client = MockClient((r) async {
        asked = r.url;
        return _json(_readyBody());
      });
      final repo = LibraryRepository(
        ApiClient(httpClient: client, baseUrl: _server),
      );
      final w = await repo.waveform(7);
      expect(asked.path, '/api/v1/tracks/7/waveform');
      expect(w.status, WaveformStatus.ready);
      expect(w.peaks, hasLength(120));
    });

    test('a 202 pending answer is read, not treated as an error', () async {
      final client = MockClient(
        (_) async => _json({'status': 'pending', 'peaks': null}, 202),
      );
      final repo = LibraryRepository(
        ApiClient(httpClient: client, baseUrl: _server),
      );
      expect((await repo.waveform(7)).status, WaveformStatus.pending);
    });

    test('a 404 for a missing file is thrown for the provider to handle', () {
      final client = MockClient(
        (_) async => _json({
          'error': {'code': 'not_found', 'message': 'gone'},
        }, 404),
      );
      final repo = LibraryRepository(
        ApiClient(httpClient: client, baseUrl: _server),
      );
      expect(repo.waveform(7), throwsA(isA<HttpStatusException>()));
    });
  });

  group('trackWaveformProvider', () {
    final key = (server: _server, trackId: 7);

    test('a ready answer is returned at once', () async {
      var requests = 0;
      final c = _container(
        MockClient((_) async {
          requests++;
          return _json(_readyBody());
        }),
      );
      final w = await _load(c, key);
      expect(w.status, WaveformStatus.ready);
      expect(requests, 1);
    });

    test(
      'keeps asking while the server is analysing, then gets the peaks',
      () async {
        var requests = 0;
        final c = _container(
          MockClient((_) async {
            requests++;
            if (requests < 3) {
              return _json({'status': 'pending', 'peaks': null}, 202);
            }
            return _json(_readyBody());
          }),
        );
        final w = await _load(c, key);
        expect(w.status, WaveformStatus.ready);
        expect(requests, 3);
      },
    );

    test('stops asking after the attempt limit and reports pending', () async {
      var requests = 0;
      final c = _container(
        attempts: 3,
        MockClient((_) async {
          requests++;
          return _json({'status': 'pending', 'peaks': null}, 202);
        }),
      );
      final w = await _load(c, key);
      expect(w.status, WaveformStatus.pending);
      expect(requests, 3);
    });

    test(
      'a missing file or a network failure is unavailable, not an error',
      () async {
        final missing = _container(
          MockClient(
            (_) async => _json({
              'error': {'code': 'not_found', 'message': 'gone'},
            }, 404),
          ),
        );
        expect(
          (await missing.read(trackWaveformProvider(key).future)).status,
          WaveformStatus.unavailable,
        );

        final offline = _container(
          MockClient((_) async => throw http.ClientException('no route')),
        );
        expect(
          (await offline.read(trackWaveformProvider(key).future)).status,
          WaveformStatus.unavailable,
        );
      },
    );
  });
}
