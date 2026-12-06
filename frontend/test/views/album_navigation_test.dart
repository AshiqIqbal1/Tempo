import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/views/album_detail.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/views/artist_detail.dart';
import 'package:tempo/src/views/library.dart';
import 'package:http/http.dart' as http;

import '../support/fakes.dart';

void main() {
  final requests = <Uri>[];
  Future<http.Response> server(http.Request r) async {
    requests.add(r.url);
    if (r.url.path == '/albums') {
      return jsonResponse([
        {
          'album': 'Homogénic',
          'artist': 'Björk / Guest',
          'track_count': 2,
          'year': 1997,
          'first_track_id': 10,
        },
      ]);
    }
    if (r.url.path == '/albums/tracks') {
      return jsonResponse([
        trackJson(
          10,
          title: 'Hunter',
          artist: 'Björk / Guest',
          album: 'Homogénic',
        ),
        trackJson(
          11,
          title: 'Jóga',
          artist: 'Björk / Guest',
          album: 'Homogénic',
        ),
      ]);
    }
    return http.Response('not found', 404);
  }

  clientTestWidgets('tapping an album opens that album, not the artist page', (
    tester,
  ) async {
    requests.clear();
    await tester.pumpWidget(host(const AlbumBrowser(), handler: FakeHandler()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Homogénic'));
    await tester.pumpAndSettle();

    expect(find.byType(AlbumDetailView), findsOneWidget);
    expect(find.byType(ArtistDetailView), findsNothing);
    expect(find.text('Hunter'), findsOneWidget);
    expect(find.text('Jóga'), findsOneWidget);
    final req = requests.firstWhere((u) => u.path == '/albums/tracks');
    expect(req.queryParameters, {
      'album': 'Homogénic',
      'artist': 'Björk / Guest',
    });
    expect(requests.where((u) => u.path == '/artists/tracks'), isEmpty);
  }, handler: server);

  clientTestWidgets('Play on an album queues its tracks in order', (
    tester,
  ) async {
    final handler = FakeHandler();
    await tester.pumpWidget(host(const AlbumBrowser(), handler: handler));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Homogénic'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(PillButton, 'Play'));
    await tester.pumpAndSettle();
    expect(handler.loaded.single.map((t) => t.id), [10, 11]);
  }, handler: server);

  clientTestWidgets(
    'an album the server fails to return stops loading',
    (tester) async {
      await tester.pumpWidget(
        host(
          const AlbumDetailView(album: 'Homogénic', artist: 'Björk'),
          handler: FakeHandler(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Could not load tracks'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    },
    handler: (_) async => http.Response('server error', 500),
  );

  final pending = Completer<http.Response>();
  clientTestWidgets('leaving an album before it loads is safe', (tester) async {
    await tester.pumpWidget(
      host(
        const AlbumDetailView(album: 'Homogénic', artist: 'Björk'),
        handler: FakeHandler(),
      ),
    );
    await tester.pumpWidget(const SizedBox());
    pending.complete(jsonResponse([trackJson(10)]));
    await tester.pump(const Duration(seconds: 31));
    expect(tester.takeException(), isNull);
  }, handler: (_) => pending.future);
}
