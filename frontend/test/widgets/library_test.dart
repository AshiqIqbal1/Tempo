import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/widgets/buttons.dart';

import '../support/fakes.dart';

const _emptyText = 'Your library is empty';
const _saved = 'http://192.168.1.10:8081';

void main() {
  testWidgets(
    'an empty library (JSON null) shows the empty state, not the network error',
    (tester) async {
      final server = FakeServer()..healthyEmpty();
      await pumpTempo(tester, server: server, savedServerUrl: _saved);
      await tester.pumpAndSettle();

      expect(find.text(_emptyText), findsOneWidget);
      expect(find.text('Could not load library'), findsNothing);
      expect(find.text('Retry'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an empty library ([]) shows the empty state', (tester) async {
    final server = FakeServer()
      ..healthyEmpty()
      ..json('GET', '/tracks/shuffle', <Object>[]);
    await pumpTempo(tester, server: server, savedServerUrl: _saved);
    await tester.pumpAndSettle();

    expect(find.text(_emptyText), findsOneWidget);
  });

  testWidgets('the empty state can reload after a scan', (tester) async {
    final server = FakeServer()..healthyEmpty();
    await pumpTempo(tester, server: server, savedServerUrl: _saved);
    await tester.pumpAndSettle();

    server.healthyWithMusic();
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();

    expect(find.text(_emptyText), findsNothing);
    expect(find.text('Album One'), findsOneWidget, reason: 'Recently added');
  });

  testWidgets('Refresh on the empty state shows progress and any failure', (
    tester,
  ) async {
    final server = FakeServer()..healthyEmpty();
    await pumpTempo(tester, server: server, savedServerUrl: _saved);
    await tester.pumpAndSettle();

    server.json(
      'GET',
      '/tracks/shuffle',
      'failed',
      status: 503,
      delay: const Duration(seconds: 1),
    );
    await tester.tap(find.text('Refresh'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);

    await tester.pumpAndSettle();
    expect(find.text(_emptyText), findsOneWidget);
    expect(
      find.text('The server returned an error (HTTP 503)'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a server that is down shows an error with Retry, and Retry recovers',
    (tester) async {
      final server = FakeServer()
        ..healthyWithMusic()
        ..down = true;
      await pumpTempo(tester, server: server, savedServerUrl: _saved);
      await tester.pump();
      await tester.pump();

      expect(find.text('Could not load library'), findsOneWidget);
      expect(find.text('Could not reach the server'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(tester.takeException(), isNull);

      server.down = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.text('Library'), findsWidgets);
      expect(find.text('Album One'), findsOneWidget, reason: 'Recently added');
      expect(find.text('Retry'), findsNothing);
    },
  );

  testWidgets('a server that stops answering times out with Retry after 30 s', (
    tester,
  ) async {
    final server = FakeServer()
      ..healthyWithMusic()
      ..hang = true;
    await pumpTempo(tester, server: server, savedServerUrl: _saved);
    await tester.pump(const Duration(seconds: 29));
    expect(find.text('Retry'), findsNothing);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Could not load library'), findsOneWidget);
    expect(find.text('The server took too long to respond'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tracks with missing fields still render', (tester) async {
    final server = FakeServer()
      ..healthyEmpty()
      ..json('GET', '/tracks/shuffle', [
        {'id': 1},
        {'title': 'dropped, no id'},
      ])
      ..json('GET', '/tracks', [
        {'id': 1},
        {'title': 'dropped, no id'},
      ]);
    await pumpTempo(tester, server: server, savedServerUrl: _saved);
    await tester.pumpAndSettle();
    // The song list is on its own screen, opened from the Browse row.
    await tester.tap(find.byKey(const Key('browse-songs')));
    await tester.pumpAndSettle();

    expect(find.text('Unknown Title'), findsOneWidget);
    expect(find.text('Unknown Artist'), findsOneWidget);
    expect(find.text('1 track'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Shuffle on an unreachable server shows the error', (
    tester,
  ) async {
    final server = FakeServer()
      ..healthyWithMusic()
      ..json('GET', '/tracks', [track(1, 'First Song')]);
    final handler = FakeAudioHandler();
    await pumpTempo(
      tester,
      server: server,
      handler: handler,
      savedServerUrl: _saved,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('browse-songs')));
    await tester.pumpAndSettle();

    server.down = true;
    await tester.tap(find.widgetWithText(PillButton, 'Shuffle'));
    await tester.pumpAndSettle();

    expect(find.text('Could not reach the server'), findsOneWidget);
    expect(handler.loadedQueues, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the library requests the saved server, never a compiled-in address',
    (tester) async {
      final server = FakeServer()..healthyWithMusic();
      await pumpTempo(
        tester,
        server: server,
        savedServerUrl: 'http://10.1.2.3:9000',
      );
      await tester.pumpAndSettle();

      expect(server.requests, isNotEmpty);
      for (final r in server.requests) {
        expect(r.url.origin, 'http://10.1.2.3:9000');
      }
    },
  );
}
