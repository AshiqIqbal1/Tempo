import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/services/server_config.dart';

import '../support/fakes.dart';

const _old = 'http://192.168.1.10:8081';
const _new = 'http://10.0.0.2:8081';

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(NavigationDestination, 'Settings'));
  await tester.pumpAndSettle();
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
    // Back on the library of the new server.
    expect(find.text('First Song'), findsOneWidget);
    expect(server.requestsTo('/tracks/shuffle').last.url.origin, _new);
    for (final r in server.requests) {
      expect(r.url.origin, _new);
    }
    expect(tester.takeException(), isNull);
  });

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

      await tester.tap(find.text('First Song'));
      await tester.pumpAndSettle();
      expect(handler.hasQueue, isTrue);

      await _openSettings(tester);
      await tester.tap(find.text('Server'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), _new);
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await tester.pumpAndSettle();

      expect(handler.serverChanges, [Uri.parse(_old), Uri.parse(_new)]);
      expect(handler.hasQueue, isFalse);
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

    await tester.tap(find.text('First Song'));
    await tester.pumpAndSettle();

    final urls = tester
        .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
        .map((w) => w.imageUrl)
        .toList();
    expect(urls, isNotEmpty);
    expect(urls, everyElement(startsWith('$_old/tracks/')));
    expect(urls, contains('$_old/tracks/1/art/thumbnail'));
  });
}
