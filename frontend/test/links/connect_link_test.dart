import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/links/connect_link.dart';

import '../support/fakes.dart';
import '../support/screen_harness.dart' show settleScreen;

/// Settles, then lets a page transition (300 ms) finish.
Future<void> _settleRoute(WidgetTester tester) async {
  await settleScreen(tester);
  await tester.pump(const Duration(milliseconds: 500));
}

String _fieldText(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).controller!.text;

void main() {
  group('connectLinkTarget', () {
    test('reads a percent-encoded address', () {
      expect(
        connectLinkTarget(
          Uri.parse('tempo://connect?url=http%3A%2F%2F192.168.1.20%3A8081'),
        ),
        'http://192.168.1.20:8081',
      );
    });

    test('reads an address that is not encoded', () {
      expect(
        connectLinkTarget(
          Uri.parse('tempo://connect?url=http://tempo.lan:8081'),
        ),
        'http://tempo.lan:8081',
      );
    });

    test('keeps a path on the address', () {
      expect(
        connectLinkTarget(
          Uri.parse(
            'tempo://connect?url=https%3A%2F%2Fhome.example.com%2Ftempo',
          ),
        ),
        'https://home.example.com/tempo',
      );
    });

    test('reads a bare host and port', () {
      expect(
        connectLinkTarget(Uri.parse('tempo://connect?url=192.168.1.20:8081')),
        '192.168.1.20:8081',
      );
    });

    test('is not a connect link without an address', () {
      expect(connectLinkTarget(Uri.parse('tempo://connect')), isNull);
      expect(connectLinkTarget(Uri.parse('tempo://connect?url=')), isNull);
      expect(connectLinkTarget(Uri.parse('tempo://connect?url=%20')), isNull);
      expect(connectLinkTarget(Uri.parse('tempo://connect?other=1')), isNull);
    });

    test('is not a connect link for another scheme or host', () {
      expect(
        connectLinkTarget(Uri.parse('https://connect?url=http://a:1')),
        isNull,
      );
      expect(
        connectLinkTarget(Uri.parse('tempo://settings?url=http://a:1')),
        isNull,
      );
      expect(connectLinkTarget(Uri.parse('tempo:///connect?url=a')), isNull);
    });
  });

  group('the connect screen', () {
    testWidgets('a link that starts the app fills in the address', (
      tester,
    ) async {
      final server = FakeServer()..healthyEmpty();
      await pumpTempo(
        tester,
        server: server,
        app: true,
        links: FakeDeepLinks(
          Uri.parse('tempo://connect?url=http%3A%2F%2F192.168.1.20%3A8081'),
        ),
      );
      await settleScreen(tester);

      expect(find.text('Connect to server'), findsOneWidget);
      expect(_fieldText(tester), 'http://192.168.1.20:8081');
    });

    testWidgets('a link opened while the app is running fills it in too', (
      tester,
    ) async {
      final server = FakeServer()..healthyEmpty();
      final links = FakeDeepLinks();
      await pumpTempo(tester, server: server, app: true, links: links);
      await settleScreen(tester);
      expect(_fieldText(tester), isEmpty);

      links.open(Uri.parse('tempo://connect?url=http://tempo.lan:8081'));
      await settleScreen(tester);

      expect(_fieldText(tester), 'http://tempo.lan:8081');
    });

    testWidgets('a newer link replaces the address from an older one', (
      tester,
    ) async {
      final server = FakeServer()..healthyEmpty();
      final links = FakeDeepLinks(Uri.parse('tempo://connect?url=http://a:1'));
      await pumpTempo(tester, server: server, app: true, links: links);
      await settleScreen(tester);
      links.open(Uri.parse('tempo://connect?url=http://b:2'));
      await settleScreen(tester);
      expect(_fieldText(tester), 'http://b:2');
    });

    testWidgets('a link for something else changes nothing', (tester) async {
      final server = FakeServer()..healthyEmpty();
      final links = FakeDeepLinks(Uri.parse('tempo://settings?url=http://a:1'));
      await pumpTempo(tester, server: server, app: true, links: links);
      await settleScreen(tester);
      links.open(Uri.parse('https://example.com/?url=http://a:1'));
      await settleScreen(tester);
      expect(_fieldText(tester), isEmpty);
    });

    testWidgets('the link only fills in the address, it never connects', (
      tester,
    ) async {
      final server = FakeServer()..healthyEmpty();
      await pumpTempo(
        tester,
        server: server,
        app: true,
        links: FakeDeepLinks(Uri.parse('tempo://connect?url=http://a:1')),
      );
      await settleScreen(tester);
      expect(server.requests, isEmpty);
      expect(find.text('Connect to server'), findsOneWidget);
    });

    testWidgets('Connect then checks the address and moves on to sign in', (
      tester,
    ) async {
      final server = FakeServer()..healthyEmpty();
      await pumpTempo(
        tester,
        server: server,
        app: true,
        session: null,
        links: FakeDeepLinks(Uri.parse('tempo://connect?url=http://a:1')),
      );
      await settleScreen(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await settleScreen(tester);
      expect(server.requestsTo('/health'), hasLength(1));
      expect(find.text('Sign in'), findsWidgets);
    });
  });

  group('while the app is open on a server', () {
    testWidgets('a link opens the connect screen over the app, filled in', (
      tester,
    ) async {
      final server = FakeServer()..healthyEmpty();
      final links = FakeDeepLinks();
      await pumpTempo(
        tester,
        server: server,
        app: true,
        savedServerUrl: testServer,
        links: links,
      );
      await settleScreen(tester);
      expect(find.text('Connect to server'), findsNothing);

      links.open(Uri.parse('tempo://connect?url=http://other.lan:8081'));
      await settleScreen(tester);

      expect(find.text('Connect to server'), findsOneWidget);
      expect(_fieldText(tester), 'http://other.lan:8081');
      // It can be backed out of.
      expect(find.byType(BackButton), findsOneWidget);
    });

    testWidgets('connecting to the other server asks to sign in again', (
      tester,
    ) async {
      final server = FakeServer()..healthyEmpty();
      final links = FakeDeepLinks();
      await pumpTempo(
        tester,
        server: server,
        app: true,
        savedServerUrl: testServer,
        links: links,
      );
      await settleScreen(tester);

      links.open(Uri.parse('tempo://connect?url=http://other.lan:8081'));
      await settleScreen(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await _settleRoute(tester);

      expect(find.text('Connect to server'), findsNothing);
      expect(find.byKey(const Key('sign-in-submit')), findsOneWidget);
    });

    testWidgets('backing out keeps the app as it was', (tester) async {
      final server = FakeServer()..healthyEmpty();
      final links = FakeDeepLinks();
      await pumpTempo(
        tester,
        server: server,
        app: true,
        savedServerUrl: testServer,
        links: links,
      );
      await settleScreen(tester);
      links.open(Uri.parse('tempo://connect?url=http://other.lan:8081'));
      await settleScreen(tester);

      await tester.tap(find.byType(BackButton));
      await _settleRoute(tester);

      expect(find.text('Connect to server'), findsNothing);
      expect(find.byKey(const Key('sign-in-submit')), findsNothing);
    });
  });
}

const testServer = 'http://tempo.test:8081';
