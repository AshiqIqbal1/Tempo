import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/widgets/nav_bar.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/services/server_config.dart';
import 'package:tempo/src/widgets/state_views.dart';

import '../support/fakes.dart';

const _old = 'http://192.168.1.10:8081';
const _new = 'http://10.0.0.2:8081';

/// The Library plays from its Start listening card (the hero), which starts a
/// shuffled mix of the library.
Finder _heroPlay() => find.descendant(
  of: find.byKey(const Key('library-hero')),
  matching: find.byIcon(Icons.play_arrow_rounded),
);

/// An album as the server lists it, for the Library's Recently added row.
Map<String, Object?> _album(String name) => {
  'album': name,
  'artist': 'Artist One',
  'track_count': 7,
  'year': 2020,
  'first_track_id': 1,
};

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(TempoNavBar),
      matching: find.bySemanticsLabel('Settings'),
    ),
  );
  await tester.pumpAndSettle();
}

/// A new server is a new account: the session of the old one is dropped, so
/// the app asks for a sign in there. This signs in as alice and returns right
/// after tapping, without waiting for the library to load.
Future<void> _signInAgain(WidgetTester tester, FakeServer server) async {
  expect(find.byKey(const Key('login-username')), findsOneWidget);
  server.json('POST', '/api/v1/login', {
    'token': 'tok-new-server',
    'expires_at': '2027-01-04T00:00:00Z',
    'user': {'id': 1, 'username': 'alice', 'role': 'admin'},
  });
  await tester.enterText(find.byKey(const Key('login-username')), 'alice');
  await tester.enterText(find.byKey(const Key('login-password')), 'password1');
  await tester.tap(find.byKey(const Key('sign-in-submit')));
}

/// Opens Settings > Server, enters [url] and taps Connect, without waiting.
Future<void> _connectTo(WidgetTester tester, String url) async {
  await _openSettings(tester);
  await tester.tap(find.text('Server'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), url);
  await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
}

void main() {
  testWidgets('Settings shows the saved server', (tester) async {
    final server = FakeServer()..healthyWithMusic();
    await pumpTempo(tester, server: server, savedServerUrl: _old);
    await tester.pumpAndSettle();
    await _openSettings(tester);

    expect(find.text('Server'), findsOneWidget);
    expect(find.text(_old), findsOneWidget);
  });

  testWidgets('the server can be changed from Settings', (tester) async {
    final server = FakeServer()..healthyWithMusic();
    final prefs = await pumpTempo(tester, server: server, savedServerUrl: _old);
    await tester.pumpAndSettle();
    await _openSettings(tester);

    await tester.tap(find.text('Server'));
    await tester.pumpAndSettle();
    expect(find.text('Connect to server'), findsOneWidget);
    expect(find.widgetWithText(TextField, _old), findsOneWidget);

    server.requests.clear();
    await tester.enterText(find.byType(TextField), '10.0.0.2:8081/');
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pumpAndSettle();

    expect(prefs.getString(serverUrlPrefsKey), _new);
    expect(find.text('Connect to server'), findsNothing);
    // The old account does not carry over to the new server.
    await _signInAgain(tester, server);
    await tester.pumpAndSettle();
    // Back on the library of the new server.
    expect(find.text('Album One'), findsOneWidget);
    expect(server.requestsTo('/tracks/shuffle').last.url.origin, _new);
    for (final r in server.requests) {
      expect(r.url.origin, _new);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('the library never shows the old server\'s tracks', (
    tester,
  ) async {
    final server = FakeServer()..healthyWithMusic();
    server.on('GET', '/albums', (request) {
      if (request.url.origin == _new) {
        return FakeResponse([_album('New Album')]);
      }
      return FakeResponse([_album('Old Album')]);
    });
    server.on('GET', '/tracks/shuffle', (request) {
      if (request.url.origin == _new) {
        return FakeResponse([
          track(7, 'New Song'),
        ], delay: const Duration(seconds: 1));
      }
      return FakeResponse([track(1, 'Old Song')]);
    });
    await pumpTempo(tester, server: server, savedServerUrl: _old);
    await tester.pumpAndSettle();
    expect(find.text('Old Album'), findsOneWidget);

    await _connectTo(tester, _new);
    await tester.pumpAndSettle();
    expect(find.text('Old Album'), findsNothing);
    await _signInAgain(tester, server);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // The new server is still answering: a spinner, not the old list.
    expect(find.text('Connect to server'), findsNothing);
    expect(find.byType(LoadingView), findsOneWidget);
    expect(find.text('Old Album'), findsNothing);

    await tester.pumpAndSettle();
    expect(find.text('New Album'), findsOneWidget);
    expect(find.text('Old Album'), findsNothing);
  });

  testWidgets(
    'a library that fails on the new server shows the error, not old tracks',
    (tester) async {
      final server = FakeServer()..healthyWithMusic();
      server.on('GET', '/albums', (request) {
        return request.url.origin == _new
            ? const FakeResponse('failed', status: 500)
            : FakeResponse([_album('Old Album')]);
      });
      server.on(
        'GET',
        '/tracks/shuffle',
        (request) => request.url.origin == _new
            ? const FakeResponse('failed', status: 500)
            : FakeResponse([track(1, 'Old Song')]),
      );
      await pumpTempo(tester, server: server, savedServerUrl: _old);
      await tester.pumpAndSettle();
      expect(find.text('Old Album'), findsOneWidget);

      await _connectTo(tester, _new);
      await tester.pumpAndSettle();
      await _signInAgain(tester, server);
      await tester.pumpAndSettle();

      expect(find.text('Old Album'), findsNothing);
      expect(find.text('Could not load library'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    },
  );

  testWidgets('an unreachable new server keeps the old one', (tester) async {
    final server = FakeServer()..healthyWithMusic();
    final prefs = await pumpTempo(tester, server: server, savedServerUrl: _old);
    await tester.pumpAndSettle();
    await _openSettings(tester);
    await tester.tap(find.text('Server'));
    await tester.pumpAndSettle();

    server.down = true;
    await tester.enterText(find.byType(TextField), '10.0.0.2:8081');
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Could not reach $_new'), findsOneWidget);
    expect(prefs.getString(serverUrlPrefsKey), _old);

    // Going back leaves the old server in place.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text(_old), findsOneWidget);
  });

  testWidgets(
    'changing servers while playing tells the player about the new server',
    (tester) async {
      final server = FakeServer()..healthyWithMusic();
      final handler = FakeAudioHandler();
      await pumpTempo(
        tester,
        server: server,
        handler: handler,
        savedServerUrl: _old,
      );
      await tester.pumpAndSettle();
      expect(handler.serverChanges, [Uri.parse(_old)]);

      await tester.tap(_heroPlay());
      await tester.pumpAndSettle();
      expect(handler.hasQueue, isTrue);

      await _openSettings(tester);
      await tester.tap(find.text('Server'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), _new);
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await tester.pumpAndSettle();

      expect(handler.serverChanges, [Uri.parse(_old), Uri.parse(_new)]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the mini player artwork uses the saved server', (tester) async {
    final server = FakeServer()..healthyWithMusic();
    final handler = FakeAudioHandler();
    await pumpTempo(
      tester,
      server: server,
      handler: handler,
      savedServerUrl: _old,
    );
    await tester.pumpAndSettle();

    await tester.tap(_heroPlay());
    await tester.pumpAndSettle();

    final urls = tester
        .widgetList<TempoCover>(find.byType(TempoCover))
        .map((w) => w.url)
        .whereType<String>()
        .toList();
    expect(urls, isNotEmpty);
    expect(urls, everyElement(startsWith('$_old/tracks/')));
    expect(urls, contains('$_old/tracks/1/art/thumbnail'));
  });
}
