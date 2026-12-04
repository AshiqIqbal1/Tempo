import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/models/playlist.dart';
import 'package:frontend/src/views/playlist_detail.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:http/http.dart' as http;

import '../support/fakes.dart';

/// A playlist server holding [ids] in order, paged like the real endpoint.
class FakePlaylistServer {
  FakePlaylistServer(int count, {this.deleteStatus = 204})
    : ids = List.generate(count, (i) => i + 1);

  final List<int> ids;
  final int deleteStatus;
  final List<http.Request> requests = [];
  Completer<void>? gate;

  Future<http.Response> handle(http.Request r) async {
    requests.add(r);
    if (gate != null) await gate!.future;
    if (r.method == 'DELETE') {
      final id = int.parse(r.url.pathSegments.last);
      if (deleteStatus == 204) ids.remove(id);
      return http.Response('', deleteStatus);
    }
    final limit = int.tryParse(r.url.queryParameters['limit'] ?? '') ?? 20;
    final offset = int.tryParse(r.url.queryParameters['offset'] ?? '') ?? 0;
    final page = ids.skip(offset).take(limit).map(trackJson).toList();
    return jsonResponse(page);
  }
}

PlaylistModel playlist(int count) =>
    PlaylistModel(id: 7, name: 'Mix', trackCount: count);

Future<FakeHandler> open(WidgetTester tester, int count) async {
  final handler = FakeHandler();
  await tester.pumpWidget(
    host(PlaylistDetailView(playlist: playlist(count)), handler: handler),
  );
  await tester.pumpAndSettle();
  return handler;
}

void main() {
  clientTestWidgets(
    'a playlist the server fails to return stops loading',
    (tester) async {
      await open(tester, 3);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text("Can't load this playlist"), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    },
    handler: (_) async => http.Response('server error', 500),
  );

  group('Play All', () {
    for (final count in [1, 20, 21, 45, 450]) {
      final server = FakePlaylistServer(count);
      clientTestWidgets('queues all $count tracks in order', (tester) async {
        final handler = await open(tester, count);
        await tester.tap(find.byType(PlayFab));
        await tester.pumpAndSettle();
        expect(handler.loaded, hasLength(1));
        expect(
          handler.loaded.single.map((t) => t.id).toList(),
          List.generate(count, (i) => i + 1),
        );
        expect(handler.loadedIndex.single, 0);
      }, handler: server.handle);
    }

    final empty = FakePlaylistServer(0);
    clientTestWidgets(
      'empty playlist shows the empty state and no Play All',
      (tester) async {
        final handler = await open(tester, 0);
        expect(find.text('No tracks yet'), findsOneWidget);
        expect(find.byType(PlayFab), findsNothing);
        expect(handler.loaded, isEmpty);
      },
      handler: empty.handle,
    );

    final slow = FakePlaylistServer(100);
    clientTestWidgets('rapid repeated taps queue the playlist once', (
      tester,
    ) async {
      final handler = await open(tester, 100);
      slow.gate = Completer<void>();
      await tester.tap(find.byType(PlayFab));
      await tester.pump();
      await tester.tap(find.byType(PlayFab), warnIfMissed: false);
      await tester.tap(find.byType(PlayFab), warnIfMissed: false);
      slow.gate!.complete();
      await tester.pumpAndSettle();
      expect(handler.loaded, hasLength(1));
      expect(handler.loaded.single, hasLength(100));
    }, handler: slow.handle);

    final tapRow = FakePlaylistServer(45);
    clientTestWidgets(
      'tapping a row queues the whole playlist from that row',
      (tester) async {
        final handler = await open(tester, 45);
        await tester.tap(find.text('Track 3'));
        await tester.pumpAndSettle();
        expect(handler.loaded.single, hasLength(45));
        expect(handler.loadedIndex.single, 2);
      },
      handler: tapRow.handle,
    );
  });

  group('remove from playlist', () {
    final ok = FakePlaylistServer(3);
    clientTestWidgets('removes the track and updates the list', (tester) async {
      await open(tester, 3);
      await tester.drag(find.text('Track 2'), const Offset(-600, 0));
      await tester.pumpAndSettle();
      expect(find.text('Track 2'), findsNothing);
      expect(find.text('Track 1'), findsOneWidget);
      expect(find.text('Track 3'), findsOneWidget);
      final del = ok.requests.where((r) => r.method == 'DELETE').single;
      expect(del.url.path, '/playlists/7/tracks/2');
      expect(find.text('2 tracks'), findsOneWidget);
    }, handler: ok.handle);

    final bad = FakePlaylistServer(3, deleteStatus: 500);
    clientTestWidgets('keeps the track and shows an error when it fails', (
      tester,
    ) async {
      await open(tester, 3);
      await tester.drag(find.text('Track 2'), const Offset(-600, 0));
      await tester.pumpAndSettle();
      expect(find.text('Track 2'), findsOneWidget);
      expect(find.text('Could not remove track'), findsOneWidget);
    }, handler: bad.handle);

    final playing = FakePlaylistServer(3);
    clientTestWidgets(
      'removing the playing track does not interrupt playback',
      (tester) async {
        final handler = FakeHandler()..fakeCurrent = trackModel(2);
        await tester.pumpWidget(
          host(PlaylistDetailView(playlist: playlist(3)), handler: handler),
        );
        await tester.pumpAndSettle();
        await tester.drag(find.text('Track 2'), const Offset(-600, 0));
        await tester.pumpAndSettle();
        expect(find.text('Track 2'), findsNothing);
        expect(handler.stops, 0);
        expect(handler.loaded, isEmpty);
      },
      handler: playing.handle,
    );

    final last = FakePlaylistServer(1);
    clientTestWidgets('removing the last track shows the empty state', (
      tester,
    ) async {
      await open(tester, 1);
      await tester.drag(find.text('Track 1'), const Offset(-600, 0));
      await tester.pumpAndSettle();
      expect(find.text('No tracks yet'), findsOneWidget);
    }, handler: last.handle);
  });
}
