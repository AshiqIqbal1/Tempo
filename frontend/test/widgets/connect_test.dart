import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/services/server_config.dart';

import '../support/fakes.dart';

Finder get _field => find.byType(TextField);
Finder get _connect => find.widgetWithText(FilledButton, 'Connect');

Future<void> _submit(WidgetTester tester, String input) async {
  await tester.enterText(_field, input);
  await tester.tap(_connect);
  await tester.pump();
}

void main() {
  testWidgets('a fresh install shows the Connect to server screen', (
    tester,
  ) async {
    final server = FakeServer()..healthyEmpty();
    await pumpTempo(tester, server: server);
    await tester.pump();

    expect(find.text('Connect to server'), findsOneWidget);
    expect(_field, findsOneWidget);
    expect(find.text('Library'), findsNothing);
    expect(server.requests, isEmpty);
  });

  testWidgets('a URL whose /health responds is saved and the library opens', (
    tester,
  ) async {
    final server = FakeServer()..healthyWithMusic();
    final handler = FakeAudioHandler();
    final prefs = await pumpTempo(tester, server: server, handler: handler);

    await _submit(tester, '192.168.1.10:8081');
    await tester.pumpAndSettle();

    expect(prefs.getString(serverUrlPrefsKey), 'http://192.168.1.10:8081');
    expect(find.text('Connect to server'), findsNothing);
    expect(find.text('Library'), findsWidgets);
    expect(find.text('First Song'), findsOneWidget);
    expect(server.requestsTo('/health').single.url.host, '192.168.1.10');
    expect(handler.serverChanges.last, Uri.parse('http://192.168.1.10:8081'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('it falls back to GET /playlists while /health is missing', (
    tester,
  ) async {
    final server = FakeServer()
      ..json('GET', '/playlists', <Object>[])
      ..json('GET', '/tracks/shuffle', <Object>[]);
    final prefs = await pumpTempo(tester, server: server);

    await _submit(tester, 'http://tempo.lan:8081');
    await tester.pumpAndSettle();

    expect(prefs.getString(serverUrlPrefsKey), 'http://tempo.lan:8081');
    expect(server.requestsTo('/health'), hasLength(1));
    expect(find.text('Connect to server'), findsNothing);
  });

  testWidgets('an unreachable URL shows "Could not reach <url>" within 10 s', (
    tester,
  ) async {
    final server = FakeServer()..hang = true;
    final prefs = await pumpTempo(tester, server: server);

    await _submit(tester, '100.64.0.9:8081');
    await tester.pump(const Duration(seconds: 9));
    expect(find.text('Could not reach http://100.64.0.9:8081'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Could not reach http://100.64.0.9:8081'), findsOneWidget);
    expect(prefs.getString(serverUrlPrefsKey), isNull);
    expect(_connect, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a refused connection shows the error immediately', (
    tester,
  ) async {
    final server = FakeServer()..down = true;
    await pumpTempo(tester, server: server);

    await _submit(tester, '192.168.1.10:8081');
    await tester.pump();

    expect(
      find.text('Could not reach http://192.168.1.10:8081'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a web server that is not Tempo is reported as such', (
    tester,
  ) async {
    final server = FakeServer();
    final prefs = await pumpTempo(tester, server: server);

    await _submit(tester, 'example.com');
    await tester.pumpAndSettle();

    expect(
      find.text('No Tempo server found at http://example.com'),
      findsOneWidget,
    );
    expect(prefs.getString(serverUrlPrefsKey), isNull);
  });

  testWidgets('garbage input shows a hint and sends no request', (
    tester,
  ) async {
    final server = FakeServer()..healthyEmpty();
    await pumpTempo(tester, server: server);

    await _submit(tester, 'not a url!!');
    await tester.pump();

    expect(find.textContaining('192.168.1.10:8081'), findsWidgets);
    expect(find.text('Connect to server'), findsOneWidget);
    expect(server.requests, isEmpty);
  });

  testWidgets(
    'spaces, trailing slashes and https are normalized before saving',
    (tester) async {
      final server = FakeServer()..healthyEmpty();
      final prefs = await pumpTempo(tester, server: server);

      await _submit(tester, '  https://music.example.com/  ');
      await tester.pumpAndSettle();

      expect(prefs.getString(serverUrlPrefsKey), 'https://music.example.com');
      expect(
        server.requestsTo('/health').single.url.toString(),
        'https://music.example.com/health',
      );
    },
  );

  testWidgets('a slow check can be cancelled', (tester) async {
    final server = FakeServer()
      ..json('GET', '/health', {
        'status': 'ok',
      }, delay: const Duration(seconds: 5));
    final prefs = await pumpTempo(tester, server: server);

    await _submit(tester, '192.168.1.10:8081');
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pump();
    expect(_connect, findsOneWidget);

    // The late answer must not connect.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(prefs.getString(serverUrlPrefsKey), isNull);
    expect(find.text('Connect to server'), findsOneWidget);
  });

  testWidgets('a saved server skips the connect screen', (tester) async {
    final server = FakeServer()..healthyWithMusic();
    await pumpTempo(
      tester,
      server: server,
      savedServerUrl: 'http://192.168.1.10:8081',
    );
    await tester.pumpAndSettle();

    expect(find.text('Connect to server'), findsNothing);
    expect(find.text('First Song'), findsOneWidget);
    expect(
      server.requestsTo('/tracks/shuffle').single.url.host,
      '192.168.1.10',
    );
  });

  testWidgets('a server redirecting http to https is saved as https', (
    tester,
  ) async {
    final server = FakeServer()..healthyWithMusic();
    server.on(
      'GET',
      '/health',
      (req) => req.url.scheme == 'http'
          ? const FakeResponse(
              '',
              status: 308,
              headers: {'location': 'https://music.example.com/health'},
            )
          : const FakeResponse({'status': 'ok'}),
    );
    final prefs = await pumpTempo(tester, server: server);

    await _submit(tester, 'music.example.com');
    await tester.pumpAndSettle();

    expect(prefs.getString(serverUrlPrefsKey), 'https://music.example.com');
    expect(find.text('Connected to https://music.example.com'), findsOneWidget);
    expect(find.text('First Song'), findsOneWidget);
    expect(
      server.requestsTo('/tracks/shuffle').single.url.origin,
      'https://music.example.com',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a redirect to another host saves nothing and names it', (
    tester,
  ) async {
    final server = FakeServer()
      ..json(
        'GET',
        '/health',
        '',
        status: 301,
        headers: {'location': 'https://music.example.com/health'},
      );
    final prefs = await pumpTempo(tester, server: server);

    await _submit(tester, '192.168.1.10:8081');
    await tester.pumpAndSettle();

    expect(
      find.text(
        'The server at http://192.168.1.10:8081 redirects to '
        'https://music.example.com. Enter that address instead.',
      ),
      findsOneWidget,
    );
    expect(prefs.getString(serverUrlPrefsKey), isNull);
    expect(find.text('Connect to server'), findsOneWidget);
    expect(server.requests.map((r) => r.url.host).toSet(), {'192.168.1.10'});
  });
}
