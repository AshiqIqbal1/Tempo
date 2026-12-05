import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tempo/src/auth/session_store.dart';
import 'package:tempo/src/views/connect_server.dart';
import 'package:tempo/src/widgets/nav_bar.dart';

import '../support/fakes.dart';
import '../support/screen_harness.dart' show settleScreen;

const _server = 'http://tempo.test:8081';

Map<String, Object?> _sessionBody({
  String token = 'tok-new',
  String username = 'alice',
  String role = 'admin',
}) => {
  'token': token,
  'expires_at': '2027-01-04T00:00:00Z',
  'user': {'id': 1, 'username': username, 'role': role},
};

Map<String, Object?> _error(String code, String message) => {
  'error': {'code': code, 'message': message},
};

FakeServer _newServer() => FakeServer()..healthyEmpty();

Future<MemorySessionStore> _open(WidgetTester tester, FakeServer server) async {
  final store = MemorySessionStore();
  await pumpTempo(
    tester,
    server: server,
    savedServerUrl: _server,
    session: null,
    sessionStore: store,
  );
  await settleScreen(tester);
  return store;
}

Future<void> _type(WidgetTester tester, String key, String text) async {
  await tester.enterText(find.byKey(Key(key)), text);
  await tester.pump();
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  final finder = find.byKey(Key(key));
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await settleScreen(tester);
}

Map<String, dynamic> _bodyOf(http.Request r) =>
    jsonDecode(r.body) as Map<String, dynamic>;

void main() {
  group('sign in', () {
    testWidgets('asks for a username and a password on this server', (
      tester,
    ) async {
      await _open(tester, _newServer());
      expect(find.text('Sign in'), findsWidgets);
      expect(find.byKey(const Key('login-username')), findsOneWidget);
      expect(find.byKey(const Key('login-password')), findsOneWidget);
      expect(find.textContaining('tempo.test:8081'), findsOneWidget);
    });

    testWidgets('hides the password', (tester) async {
      await _open(tester, _newServer());
      final field = tester.widget<TextField>(
        find.byKey(const Key('login-password')),
      );
      expect(field.obscureText, isTrue);
      expect(field.autocorrect, isFalse);
    });

    testWidgets('sends the credentials and opens the library', (tester) async {
      final server = _newServer()
        ..json('POST', '/api/v1/login', _sessionBody(token: 'tok-1'));
      final store = await _open(tester, server);

      await _type(tester, 'login-username', 'alice');
      await _type(tester, 'login-password', 'correct horse');
      await _tapKey(tester, 'sign-in-submit');

      final login = server.requestsTo('/api/v1/login').single;
      expect(_bodyOf(login), {
        'username': 'alice',
        'password': 'correct horse',
        'device_name': 'Tempo for Android',
      });
      expect(login.headers.containsKey('authorization'), isFalse);
      expect(find.byKey(const Key('login-username')), findsNothing);
      expect(find.byType(TempoNavBar), findsOneWidget);

      // The library request that follows carries the new session.
      final library = server.requestsTo('/tracks/shuffle');
      expect(library, isNotEmpty);
      expect(library.first.headers['authorization'], 'Bearer tok-1');
      expect((await store.read())?.token, 'tok-1');
    });

    testWidgets('the keyboard action submits from the password field', (
      tester,
    ) async {
      final server = _newServer()
        ..json('POST', '/api/v1/login', _sessionBody());
      await _open(tester, server);
      await _type(tester, 'login-username', 'alice');
      await _type(tester, 'login-password', 'correct horse');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settleScreen(tester);
      expect(server.requestsTo('/api/v1/login'), hasLength(1));
    });

    testWidgets('shows a wrong password as the server says it', (tester) async {
      final server = _newServer()
        ..json(
          'POST',
          '/api/v1/login',
          _error('invalid_credentials', 'invalid username or password'),
          status: 401,
        );
      final store = await _open(tester, server);
      await _type(tester, 'login-username', 'alice');
      await _type(tester, 'login-password', 'wrong');
      await _tapKey(tester, 'sign-in-submit');

      expect(find.text('invalid username or password'), findsOneWidget);
      expect(find.byKey(const Key('login-username')), findsOneWidget);
      expect(await store.read(), isNull);
    });

    testWidgets('shows a rate limit as the server says it', (tester) async {
      final server = _newServer()
        ..json(
          'POST',
          '/api/v1/login',
          _error(
            'rate_limited',
            'Too many failed attempts. Try again in 30 seconds.',
          ),
          status: 429,
        );
      await _open(tester, server);
      await _type(tester, 'login-username', 'alice');
      await _type(tester, 'login-password', 'wrong');
      await _tapKey(tester, 'sign-in-submit');
      expect(
        find.text('Too many failed attempts. Try again in 30 seconds.'),
        findsOneWidget,
      );
    });

    testWidgets('says so when the server cannot be reached', (tester) async {
      final server = _newServer();
      await _open(tester, server);
      server.down = true;
      await _type(tester, 'login-username', 'alice');
      await _type(tester, 'login-password', 'pw');
      await _tapKey(tester, 'sign-in-submit');
      expect(find.text('Could not reach the server'), findsOneWidget);
    });

    testWidgets('does not send an empty form', (tester) async {
      final server = _newServer();
      await _open(tester, server);
      await _tapKey(tester, 'sign-in-submit');
      expect(find.text('Enter a username and a password.'), findsOneWidget);
      expect(server.requestsTo('/api/v1/login'), isEmpty);

      await _type(tester, 'login-username', 'alice');
      await _tapKey(tester, 'sign-in-submit');
      expect(server.requestsTo('/api/v1/login'), isEmpty);
    });

    testWidgets('shows progress and cannot be sent twice while waiting', (
      tester,
    ) async {
      final server = _newServer()
        ..json(
          'POST',
          '/api/v1/login',
          _sessionBody(),
          delay: const Duration(seconds: 2),
        );
      await _open(tester, server);
      await _type(tester, 'login-username', 'alice');
      await _type(tester, 'login-password', 'correct horse');

      await tester.tap(find.byKey(const Key('sign-in-submit')));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(find.byKey(const Key('sign-in-submit')));
      await tester.pump();

      await tester.pump(const Duration(seconds: 3));
      await settleScreen(tester);
      expect(server.requestsTo('/api/v1/login'), hasLength(1));
    });

    testWidgets('an error is cleared when the next attempt starts', (
      tester,
    ) async {
      final server = _newServer()
        ..json(
          'POST',
          '/api/v1/login',
          _error('invalid_credentials', 'invalid username or password'),
          status: 401,
        );
      await _open(tester, server);
      await _type(tester, 'login-username', 'alice');
      await _type(tester, 'login-password', 'wrong');
      await _tapKey(tester, 'sign-in-submit');
      expect(find.text('invalid username or password'), findsOneWidget);

      server.json('POST', '/api/v1/login', _sessionBody());
      await _tapKey(tester, 'sign-in-submit');
      expect(find.text('invalid username or password'), findsNothing);
      expect(find.byKey(const Key('login-username')), findsNothing);
    });

    testWidgets('Change server opens the connect screen on this address', (
      tester,
    ) async {
      await _open(tester, _newServer());
      await _tapKey(tester, 'change-server');
      expect(find.byType(ConnectServerView), findsOneWidget);
      final field = find.descendant(
        of: find.byType(ConnectServerView),
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(field).controller!.text, _server);
    });
  });

  group('first-run setup', () {
    Future<void> openSetup(WidgetTester tester) async {
      await _tapKey(tester, 'go-setup');
    }

    testWidgets('is offered on the sign in screen', (tester) async {
      await _open(tester, _newServer());
      expect(find.byKey(const Key('go-setup')), findsOneWidget);
      await openSetup(tester);
      expect(find.text('Set up this server'), findsOneWidget);
      expect(find.byKey(const Key('setup-code')), findsOneWidget);
      expect(find.byKey(const Key('login-username')), findsOneWidget);
      expect(find.byKey(const Key('login-password')), findsOneWidget);
      expect(find.byKey(const Key('login-confirm')), findsOneWidget);
    });

    testWidgets('creates the admin with the code and signs in', (tester) async {
      final server = _newServer()
        ..json(
          'POST',
          '/api/v1/setup',
          _sessionBody(token: 'tok-admin', username: 'owner'),
          status: 201,
        );
      final store = await _open(tester, server);
      await openSetup(tester);
      await _type(tester, 'setup-code', 'ABCDE-FGHJK');
      await _type(tester, 'login-username', 'owner');
      await _type(tester, 'login-password', 'a long password');
      await _type(tester, 'login-confirm', 'a long password');
      await _tapKey(tester, 'sign-in-submit');

      final request = server.requestsTo('/api/v1/setup').single;
      expect(_bodyOf(request), {
        'code': 'ABCDE-FGHJK',
        'username': 'owner',
        'password': 'a long password',
        'device_name': 'Tempo for Android',
      });
      expect(request.headers.containsKey('authorization'), isFalse);
      expect(find.byType(TempoNavBar), findsOneWidget);
      expect((await store.read())?.username, 'owner');
    });

    testWidgets('shows a wrong code as the server says it', (tester) async {
      final server = _newServer()
        ..json(
          'POST',
          '/api/v1/setup',
          _error(
            'forbidden',
            'The setup code is missing or not valid. Find it in the server log.',
          ),
          status: 403,
        );
      await _open(tester, server);
      await openSetup(tester);
      await _type(tester, 'setup-code', 'WRONG');
      await _type(tester, 'login-username', 'owner');
      await _type(tester, 'login-password', 'a long password');
      await _type(tester, 'login-confirm', 'a long password');
      await _tapKey(tester, 'sign-in-submit');
      expect(
        find.text(
          'The setup code is missing or not valid. Find it in the server log.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('shows a weak password as the server says it', (tester) async {
      final server = _newServer()
        ..json(
          'POST',
          '/api/v1/setup',
          _error(
            'bad_request',
            'The password must be at least 8 characters long.',
          ),
          status: 400,
        );
      await _open(tester, server);
      await openSetup(tester);
      await _type(tester, 'setup-code', 'ABCDE-FGHJK');
      await _type(tester, 'login-username', 'owner');
      await _type(tester, 'login-password', 'short');
      await _type(tester, 'login-confirm', 'short');
      await _tapKey(tester, 'sign-in-submit');
      expect(
        find.text('The password must be at least 8 characters long.'),
        findsOneWidget,
      );
    });

    testWidgets('does not send passwords that differ', (tester) async {
      final server = _newServer();
      await _open(tester, server);
      await openSetup(tester);
      await _type(tester, 'setup-code', 'ABCDE-FGHJK');
      await _type(tester, 'login-username', 'owner');
      await _type(tester, 'login-password', 'a long password');
      await _type(tester, 'login-confirm', 'a long passwore');
      await _tapKey(tester, 'sign-in-submit');
      expect(find.text('The passwords do not match.'), findsOneWidget);
      expect(server.requestsTo('/api/v1/setup'), isEmpty);
    });

    testWidgets('does not send without the code', (tester) async {
      final server = _newServer();
      await _open(tester, server);
      await openSetup(tester);
      await _type(tester, 'login-username', 'owner');
      await _type(tester, 'login-password', 'a long password');
      await _type(tester, 'login-confirm', 'a long password');
      await _tapKey(tester, 'sign-in-submit');
      expect(
        find.text('Enter the setup code from the server log.'),
        findsOneWidget,
      );
      expect(server.requestsTo('/api/v1/setup'), isEmpty);
    });

    testWidgets('goes back to sign in', (tester) async {
      await _open(tester, _newServer());
      await openSetup(tester);
      await _tapKey(tester, 'go-sign-in');
      expect(find.byKey(const Key('setup-code')), findsNothing);
      expect(find.byKey(const Key('login-confirm')), findsNothing);
      expect(find.byKey(const Key('login-username')), findsOneWidget);
    });
  });

  group('invite sign-up', () {
    Future<void> openRegister(WidgetTester tester) async {
      await _tapKey(tester, 'go-register');
    }

    testWidgets('creates the account with the invite and signs in', (
      tester,
    ) async {
      final server = _newServer()
        ..json(
          'POST',
          '/api/v1/register',
          _sessionBody(token: 'tok-sam', username: 'sam', role: 'user'),
          status: 201,
        );
      final store = await _open(tester, server);
      await openRegister(tester);
      expect(find.text('Join with an invite'), findsOneWidget);
      await _type(tester, 'invite-code', 'JOIN-1234');
      await _type(tester, 'login-username', 'sam');
      await _type(tester, 'login-password', 'another password');
      await _type(tester, 'login-confirm', 'another password');
      await _tapKey(tester, 'sign-in-submit');

      final request = server.requestsTo('/api/v1/register').single;
      expect(_bodyOf(request), {
        'invite_code': 'JOIN-1234',
        'username': 'sam',
        'password': 'another password',
        'device_name': 'Tempo for Android',
      });
      expect(find.byType(TempoNavBar), findsOneWidget);
      expect((await store.read())?.username, 'sam');
    });

    testWidgets('shows a taken name as the server says it', (tester) async {
      final server = _newServer()
        ..json(
          'POST',
          '/api/v1/register',
          _error('conflict', 'That username is already taken.'),
          status: 409,
        );
      await _open(tester, server);
      await openRegister(tester);
      await _type(tester, 'invite-code', 'JOIN-1234');
      await _type(tester, 'login-username', 'sam');
      await _type(tester, 'login-password', 'another password');
      await _type(tester, 'login-confirm', 'another password');
      await _tapKey(tester, 'sign-in-submit');
      expect(find.text('That username is already taken.'), findsOneWidget);
    });

    testWidgets('shows a bad invite as the server says it', (tester) async {
      final server = _newServer()
        ..json(
          'POST',
          '/api/v1/register',
          _error('forbidden', 'The invite code is not valid or has expired.'),
          status: 403,
        );
      await _open(tester, server);
      await openRegister(tester);
      await _type(tester, 'invite-code', 'OLD');
      await _type(tester, 'login-username', 'sam');
      await _type(tester, 'login-password', 'another password');
      await _type(tester, 'login-confirm', 'another password');
      await _tapKey(tester, 'sign-in-submit');
      expect(
        find.text('The invite code is not valid or has expired.'),
        findsOneWidget,
      );
    });

    testWidgets('does not send without the invite code', (tester) async {
      final server = _newServer();
      await _open(tester, server);
      await openRegister(tester);
      await _type(tester, 'login-username', 'sam');
      await _type(tester, 'login-password', 'another password');
      await _type(tester, 'login-confirm', 'another password');
      await _tapKey(tester, 'sign-in-submit');
      expect(find.text('Enter your invite code.'), findsOneWidget);
      expect(server.requestsTo('/api/v1/register'), isEmpty);
    });

    testWidgets('switching between the forms does not leak a typed password', (
      tester,
    ) async {
      await _open(tester, _newServer());
      await _type(tester, 'login-password', 'secret');
      await _tapKey(tester, 'go-register');
      await _tapKey(tester, 'go-sign-in');
      final field = tester.widget<TextField>(
        find.byKey(const Key('login-password')),
      );
      expect(field.controller!.text, isEmpty);
    });
  });
}
