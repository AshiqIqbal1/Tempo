import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/widgets/nav_bar.dart';
import 'package:tempo/src/models/playlist.dart';
import 'package:tempo/src/views/artist_detail.dart';
import 'package:tempo/src/views/playlist_detail.dart';

import '../support/fakes.dart';

const _saved = 'http://192.168.1.10:8081';

Future<FakeServer> _browse(WidgetTester tester) async {
  final server = FakeServer()
    ..healthyWithMusic()
    ..json('GET', '/tracks', [track(1, 'First Song'), track(2, 'Second Song')]);
  await pumpTempo(tester, server: server, savedServerUrl: _saved);
  await tester.pumpAndSettle();
  expect(find.text('Album One'), findsOneWidget, reason: 'Recently added');
  return server;
}

/// Opens the Songs list from the Browse row of the Library.
Future<void> _openSongs(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('browse-songs')));
  await tester.pumpAndSettle();
  expect(find.text('First Song'), findsOneWidget);
}

Future<void> _tab(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(
      of: find.byType(TempoNavBar),
      matching: find.bySemanticsLabel(label),
    ),
  );
  await tester.pumpAndSettle();
}

void _expectRetry(WidgetTester tester) {
  expect(find.text('Retry'), findsOneWidget);
  expect(find.text('Could not reach the server'), findsOneWidget);
  expect(tester.takeException(), isNull);
}

void main() {
  group('server goes down while browsing', () {
    // The Library's Artists and Albums rows load those lists first, so the
    // full pages open on what is already loaded, without a new request.
    testWidgets('Artists keeps the loaded list when the server goes down', (
      tester,
    ) async {
      final server = await _browse(tester);
      server.down = true;
      await tester.tap(find.text('All'));
      await tester.pumpAndSettle();
      expect(find.text('Artist One'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Albums keeps the loaded list when the server goes down', (
      tester,
    ) async {
      final server = await _browse(tester);
      server.down = true;
      await tester.tap(find.text('See all'));
      await tester.pumpAndSettle();
      expect(find.text('Album One'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Songs shows an error with Retry, and Retry recovers', (
      tester,
    ) async {
      final server = await _browse(tester);
      server.down = true;
      await tester.tap(find.byKey(const Key('browse-songs')));
      await tester.pumpAndSettle();
      _expectRetry(tester);

      server.down = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('First Song'), findsOneWidget);
    });

    testWidgets('Search shows an error with Retry, and Retry recovers', (
      tester,
    ) async {
      final server = await _browse(tester);
      await _tab(tester, 'Search');
      server.down = true;
      await tester.enterText(find.byType(TextField), 'first');
      await tester.pumpAndSettle();
      _expectRetry(tester);

      server.down = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('First Song'), findsWidgets);
    });

    // The Library's Browse row loads the playlists first, so the tab shows
    // them without a new request.
    testWidgets('Playlists keeps the loaded list when the server goes down', (
      tester,
    ) async {
      final server = await _browse(tester);
      server.down = true;
      await _tab(tester, 'Playlists');
      expect(find.text('Road Trip'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // The smart playlists are loaded with the Library too, so the Playlists
    // screen, which shows them with the others, does not need the server.
    testWidgets(
      'Playlists keeps the smart playlists when the server goes down',
      (tester) async {
        final server = FakeServer()
          ..healthyWithMusic()
          ..json('GET', '/tracks', [track(1, 'First Song')])
          ..json('GET', '/api/v1/playlists', {
            'items': [
              {
                'id': -1,
                'name': 'Recently added',
                'track_count': 2,
                'smart': true,
                'builtin': true,
              },
            ],
            'next': null,
          });
        await pumpTempo(tester, server: server, savedServerUrl: _saved);
        await tester.pumpAndSettle();
        server.down = true;
        await _tab(tester, 'Playlists');
        expect(find.text('Recently added'), findsWidgets);
        expect(find.byKey(const Key('smart-badge')), findsOneWidget);
        expect(find.text('Road Trip'), findsOneWidget);
        expect(find.text('Retry'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('Artist detail shows an error with Retry, and Retry recovers', (
      tester,
    ) async {
      final server = FakeServer()
        ..healthyWithMusic()
        ..down = true;
      await pumpTempo(
        tester,
        server: server,
        savedServerUrl: _saved,
        home: const ArtistDetailView(artist: 'Artist One', trackCount: 7),
      );
      await tester.pumpAndSettle();
      _expectRetry(tester);

      server.down = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('First Song'), findsOneWidget);
    });

    testWidgets(
      'Playlist detail shows an error with Retry, and Retry recovers',
      (tester) async {
        final server = FakeServer()
          ..healthyWithMusic()
          ..down = true;
        await pumpTempo(
          tester,
          server: server,
          savedServerUrl: _saved,
          home: const PlaylistDetailView(
            playlist: PlaylistModel(id: 1, name: 'Road Trip', trackCount: 2),
          ),
        );
        await tester.pumpAndSettle();
        _expectRetry(tester);

        server.down = false;
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(find.text('Second Song'), findsOneWidget);
      },
    );

    testWidgets(
      'Playlist detail offers Retry when loading the next page fails',
      (tester) async {
        final server = FakeServer()..healthyWithMusic();
        server.on('GET', '/playlists/1/tracks', (req) {
          final offset = int.parse(req.url.queryParameters['offset'] ?? '0');
          if (offset > 0) {
            return const FakeResponse('failed', status: 500);
          }
          return FakeResponse([
            for (var i = 1; i <= 20; i++) track(i, 'Song $i'),
          ]);
        });
        await pumpTempo(
          tester,
          server: server,
          savedServerUrl: _saved,
          home: const PlaylistDetailView(
            playlist: PlaylistModel(id: 1, name: 'Road Trip', trackCount: 40),
          ),
        );
        await tester.pumpAndSettle();

        await tester.drag(
          find.byType(CustomScrollView),
          const Offset(0, -3000),
        );
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsOneWidget);
        expect(tester.takeException(), isNull);

        server.on(
          'GET',
          '/playlists/1/tracks',
          (req) => FakeResponse([track(21, 'Song 21')]),
        );
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byType(CustomScrollView),
          const Offset(0, -3000),
        );
        await tester.pumpAndSettle();
        expect(find.text('Song 21'), findsOneWidget);
      },
    );

    testWidgets('a mix tap shows a message instead of failing silently', (
      tester,
    ) async {
      final server = await _browse(tester);
      await _openSongs(tester);
      server.down = true;
      await tester.tap(find.text('Daily Mix'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Could not reach the server'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('add to playlist shows a message instead of throwing', (
      tester,
    ) async {
      final server = await _browse(tester);
      await _openSongs(tester);
      server.down = true;
      await tester.longPress(find.text('First Song'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Could not reach the server'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('add to playlist reports a failed add instead of "Added"', (
      tester,
    ) async {
      final server = await _browse(tester);
      await _openSongs(tester);
      server.json('POST', '/playlists/1/tracks', 'failed', status: 500);
      await tester.longPress(find.text('First Song'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Road Trip'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Added to'), findsNothing);
      expect(find.textContaining('Could not add to Road Trip'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a rescan while the server is down shows a message', (
      tester,
    ) async {
      final server = await _browse(tester);
      await _tab(tester, 'Settings');
      server.down = true;
      await tester.tap(find.text('Rescan library'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Could not reach the server'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'a playlist list that fails to reload after a create shows a message',
      (tester) async {
        final server = await _browse(tester);
        await _tab(tester, 'Playlists');
        server.json('GET', '/playlists', 'failed', status: 503);
        await tester.tap(find.byIcon(Icons.add_rounded).first);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'New one');
        await tester.tap(find.text('Create'));
        await tester.pumpAndSettle();

        final posts = server
            .requestsTo('/playlists')
            .where((r) => r.method == 'POST');
        expect(posts, hasLength(1));
        expect(
          find.text('The server returned an error (HTTP 503)'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'creating a playlist while the server is down shows a message',
      (tester) async {
        final server = await _browse(tester);
        await _tab(tester, 'Playlists');
        server.down = true;
        await tester.tap(find.byIcon(Icons.add_rounded).first);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'New one');
        await tester.tap(find.text('Create'));
        await tester.pump();
        await tester.pump();
        expect(
          find.textContaining('Could not create playlist'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
