import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/main.dart' show ServerGate;
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/auth/session.dart';
import 'package:tempo/src/auth/session_store.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/nav_bar.dart';

import '../support/fakes.dart';
import '../support/screen_harness.dart' show settleScreen;

const _server = 'http://tempo.test:8081';
const _expiredMessage = 'Your session expired, please sign in again';

Map<String, Object?> _error(String code, String message) => {
  'error': {'code': code, 'message': message},
};

Map<String, Object?> _sessionBody({String token = 'tok-new'}) => {
  'token': token,
  'expires_at': '2027-01-04T00:00:00Z',
  'user': {'id': 1, 'username': 'alice', 'role': 'admin'},
};

Future<void> _openTab(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(
      of: find.byType(TempoNavBar),
      matching: find.bySemanticsLabel(label),
    ),
  );
  await settleScreen(tester);
}

Future<void> _signIn(WidgetTester tester) async {
  await tester.enterText(find.byKey(const Key('login-username')), 'alice');
  await tester.enterText(find.byKey(const Key('login-password')), 'password1');
  await tester.pump();
  await tester.tap(find.byKey(const Key('sign-in-submit')));
  await settleScreen(tester);
}

void main() {
  group('staying signed in', () {
    testWidgets('a stored session opens the library without asking again', (
      tester,
    ) async {
      final server = FakeServer()..healthyEmpty();
      await pumpTempo(tester, server: server, savedServerUrl: _server);
      await settleScreen(tester);

      expect(find.byKey(const Key('login-username')), findsNothing);
      expect(find.byType(TempoNavBar), findsOneWidget);
      // Every API call carries the stored token.
      expect(server.requests, isNotEmpty);
      for (final request in server.requests) {
        expect(request.headers['authorization'], 'Bearer test-token');
      }
    });

    testWidgets('after the app is killed and reopened, still signed in', (
      tester,
    ) async {
      final server = FakeServer()
        ..healthyEmpty()
        ..json('POST', '/api/v1/login', _sessionBody(token: 'tok-kept'));
      final store = MemorySessionStore();

      // First launch: sign in.
      await pumpTempo(
        tester,
        server: server,
        savedServerUrl: _server,
        session: null,
        sessionStore: store,
      );
      await settleScreen(tester);
      await _signIn(tester);
      expect(find.byKey(const Key('login-username')), findsNothing);

      // The process is killed.
      await tester.pumpWidget(const SizedBox());

      // Second launch reads what the first one saved, as main() does.
      final reopened = FakeServer()..healthyEmpty();
      await pumpTempo(
        tester,
        server: reopened,
        savedServerUrl: _server,
        session: await store.read(),
        sessionStore: store,
      );
      await settleScreen(tester);

      expect(find.byKey(const Key('login-username')), findsNothing);
      expect(find.byType(TempoNavBar), findsOneWidget);
      expect(
        reopened.requestsTo('/tracks/shuffle').first.headers['authorization'],
        'Bearer tok-kept',
      );
    });

    testWidgets(
      'with no stored session the first screen after connecting is sign in',
      (tester) async {
        final server = FakeServer()..healthyEmpty();
        await pumpTempo(
          tester,
          server: server,
          savedServerUrl: _server,
          session: null,
        );
        await settleScreen(tester);
        expect(find.byKey(const Key('login-username')), findsOneWidget);
        expect(find.text(_expiredMessage), findsNothing);
      },
    );
  });

  group('an expired session', () {
    FakeServer expiring() => FakeServer()
      ..healthyEmpty()
      ..json(
        'GET',
        '/tracks/shuffle',
        _error('session_expired', 'Your session has expired. Sign in again.'),
        status: 401,
      );

    testWidgets('returns to sign in with the message', (tester) async {
      final store = MemorySessionStore(testSession);
      await pumpTempo(
        tester,
        server: expiring(),
        savedServerUrl: _server,
        sessionStore: store,
      );
      await settleScreen(tester);

      expect(find.text(_expiredMessage), findsOneWidget);
      expect(find.byKey(const Key('login-username')), findsOneWidget);
      expect(await store.read(), isNull);
    });

    testWidgets('stops what is playing', (tester) async {
      final handler = FakeAudioHandler();
      await pumpTempo(
        tester,
        server: expiring(),
        savedServerUrl: _server,
        handler: handler,
      );
      await settleScreen(tester);
      expect(handler.sessions.last, isNull);
    });

    testWidgets('leaves a screen opened over the library', (tester) async {
      // An album, an artist or the player is a route above the library. The
      // sign in screen has to come to the front, not wait underneath it.
      final server = FakeServer()..healthyEmpty();
      await pumpTempo(tester, server: server, savedServerUrl: _server);
      await settleScreen(tester);

      final gate = tester.element(find.byType(ServerGate));
      unawaited(
        Navigator.of(gate).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('An album')),
          ),
        ),
      );
      await settleScreen(tester);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('An album'), findsOneWidget);

      final auth = ProviderScope.containerOf(gate).read(authProvider.notifier);
      auth.expire(auth.token!);
      await settleScreen(tester);
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('An album'), findsNothing);
      expect(find.byKey(const Key('login-username')), findsOneWidget);
      expect(find.text(_expiredMessage), findsOneWidget);
    });

    testWidgets('signing in again brings the library back', (tester) async {
      final server = expiring();
      await pumpTempo(tester, server: server, savedServerUrl: _server);
      await settleScreen(tester);
      expect(find.text(_expiredMessage), findsOneWidget);

      server
        ..json('POST', '/api/v1/login', _sessionBody(token: 'tok-fresh'))
        ..json('GET', '/tracks/shuffle', null);
      await _signIn(tester);

      expect(find.byKey(const Key('login-username')), findsNothing);
      expect(find.text(_expiredMessage), findsNothing);
      expect(
        server.requestsTo('/tracks/shuffle').last.headers['authorization'],
        'Bearer tok-fresh',
      );
    });
  });

  group('Settings', () {
    testWidgets('shows who is signed in', (tester) async {
      final server = FakeServer()..healthyEmpty();
      await pumpTempo(tester, server: server, savedServerUrl: _server);
      await settleScreen(tester);
      await _openTab(tester, 'Settings');

      expect(find.byKey(const Key('settings-row-account')), findsOneWidget);
      expect(find.text('Signed in as alice'), findsOneWidget);
      expect(find.text('Administrator'), findsOneWidget);
    });

    testWidgets('shows a member as a member', (tester) async {
      final server = FakeServer()..healthyEmpty();
      await pumpTempo(
        tester,
        server: server,
        savedServerUrl: _server,
        session: const Session(token: 't', username: 'sam', role: 'user'),
      );
      await settleScreen(tester);
      await _openTab(tester, 'Settings');
      expect(find.text('Signed in as sam'), findsOneWidget);
      expect(find.text('Member'), findsOneWidget);
    });

    testWidgets('Sign out asks first, then returns to sign in', (tester) async {
      final server = FakeServer()
        ..healthyEmpty()
        ..json('POST', '/api/v1/logout', null, status: 204);
      final store = MemorySessionStore(testSession);
      final handler = FakeAudioHandler();
      await pumpTempo(
        tester,
        server: server,
        savedServerUrl: _server,
        sessionStore: store,
        handler: handler,
      );
      await settleScreen(tester);
      await _openTab(tester, 'Settings');

      await tester.ensureVisible(
        find.byKey(const Key('settings-row-sign-out')),
      );
      await tester.tap(find.byKey(const Key('settings-row-sign-out')));
      await settleScreen(tester);
      expect(find.text('Sign out of Tempo?'), findsOneWidget);
      expect(server.requestsTo('/api/v1/logout'), isEmpty);

      await tester.tap(find.byKey(const Key('confirm-sign-out')));
      await settleScreen(tester);

      expect(find.byKey(const Key('login-username')), findsOneWidget);
      // A deliberate sign out is not an expiry.
      expect(find.text(_expiredMessage), findsNothing);
      expect(await store.read(), isNull);
      expect(handler.sessions.last, isNull);
      final logout = server.requestsTo('/api/v1/logout').single;
      expect(logout.headers['authorization'], 'Bearer test-token');
    });

    testWidgets('Cancel keeps the session', (tester) async {
      final server = FakeServer()..healthyEmpty();
      final store = MemorySessionStore(testSession);
      await pumpTempo(
        tester,
        server: server,
        savedServerUrl: _server,
        sessionStore: store,
      );
      await settleScreen(tester);
      await _openTab(tester, 'Settings');
      await tester.ensureVisible(
        find.byKey(const Key('settings-row-sign-out')),
      );
      await tester.tap(find.byKey(const Key('settings-row-sign-out')));
      await settleScreen(tester);

      await tester.tap(find.text('Cancel'));
      await settleScreen(tester);

      expect(find.byKey(const Key('login-username')), findsNothing);
      expect(await store.read(), isNotNull);
      expect(server.requestsTo('/api/v1/logout'), isEmpty);
    });

    testWidgets('signing out works with the server down', (tester) async {
      final server = FakeServer()..healthyEmpty();
      final store = MemorySessionStore(testSession);
      await pumpTempo(
        tester,
        server: server,
        savedServerUrl: _server,
        sessionStore: store,
      );
      await settleScreen(tester);
      await _openTab(tester, 'Settings');
      server.down = true;
      await tester.ensureVisible(
        find.byKey(const Key('settings-row-sign-out')),
      );
      await tester.tap(find.byKey(const Key('settings-row-sign-out')));
      await settleScreen(tester);
      await tester.tap(find.byKey(const Key('confirm-sign-out')));
      await settleScreen(tester);

      expect(find.byKey(const Key('login-username')), findsOneWidget);
      expect(await store.read(), isNull);
    });
  });

  group('covers', () {
    Future<ImageProvider> coverProvider(
      WidgetTester tester, {
      Session? session = testSession,
    }) async {
      final server = FakeServer()..healthyEmpty();
      late ImageProvider provider;
      await pumpTempo(
        tester,
        server: server,
        savedServerUrl: _server,
        session: session,
        app: true,
        home: Builder(
          builder: (context) {
            provider = CoverImages.resolve(context, '$_server/tracks/1/art');
            return const SizedBox();
          },
        ),
      );
      await settleScreen(tester);
      return provider;
    }

    testWidgets('are fetched with the session', (tester) async {
      final provider = await coverProvider(tester);
      expect(provider, isA<CachedNetworkImageProvider>());
      expect((provider as CachedNetworkImageProvider).headers, {
        'Authorization': 'Bearer test-token',
      });
    });

    testWidgets('carry no header when nobody is signed in', (tester) async {
      final provider = await coverProvider(tester, session: null);
      expect(provider, isA<CachedNetworkImageProvider>());
      expect(
        (provider as CachedNetworkImageProvider).headers,
        anyOf(isNull, isEmpty),
      );
    });
  });
}
