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

  group('two-step sign in', () {
    const mfaMessage =
        'This account uses two-step verification. Update the Tempo app to '
        'sign in.';

    Map<String, Object?> challenge({
      String token = 'chal-1',
      String expires = '2099-01-01T00:05:00Z',
    }) => {
      ..._error('mfa_required', mfaMessage),
      'mfa_token': token,
      'mfa_expires_at': expires,
    };

    FakeServer enrolled() =>
        _newServer()..json('POST', '/api/v1/login', challenge(), status: 401);

    Future<MemorySessionStore> toCodeStep(
      WidgetTester tester,
      FakeServer server,
    ) async {
      final store = await _open(tester, server);
      await _type(tester, 'login-username', 'alice');
      await _type(tester, 'login-password', 'correct horse');
      await _tapKey(tester, 'sign-in-submit');
      return store;
    }

    TextField field(WidgetTester tester, String key) =>
        tester.widget<TextField>(find.byKey(Key(key)));

    testWidgets('moves to a code step on the same screen', (tester) async {
      final server = enrolled();
      final store = await toCodeStep(tester, server);

      expect(find.text('Two-step verification'), findsOneWidget);
      expect(find.byKey(const Key('mfa-code')), findsOneWidget);
      expect(find.byKey(const Key('login-username')), findsNothing);
      expect(find.byKey(const Key('login-password')), findsNothing);
      // The old-app message is not what a current app shows.
      expect(find.text(mfaMessage), findsNothing);
      expect(await store.read(), isNull);
      expect(find.byType(TempoNavBar), findsNothing);
      expect(server.requestsTo('/api/v1/login'), hasLength(1));
    });

    testWidgets('the code field is numeric, plain and limited', (tester) async {
      await toCodeStep(tester, enrolled());
      final f = field(tester, 'mfa-code');
      expect(f.keyboardType, TextInputType.number);
      expect(f.autocorrect, isFalse);
      expect(f.enableSuggestions, isFalse);
      expect(f.autofillHints, contains(AutofillHints.oneTimeCode));
    });

    testWidgets('sends the code with the challenge and opens the library', (
      tester,
    ) async {
      final server = enrolled()
        ..json('POST', '/api/v1/login/mfa', _sessionBody(token: 'tok-mfa'));
      final store = await toCodeStep(tester, server);

      await _type(tester, 'mfa-code', '012345');
      await _tapKey(tester, 'sign-in-submit');

      final request = server.requestsTo('/api/v1/login/mfa').single;
      expect(_bodyOf(request), {
        'mfa_token': 'chal-1',
        'code': '012345',
        'device_name': 'Tempo for Android',
      });
      expect(request.headers.containsKey('authorization'), isFalse);
      expect(find.byType(TempoNavBar), findsOneWidget);
      expect((await store.read())?.token, 'tok-mfa');
      // The password was sent once and never again.
      expect(server.requestsTo('/api/v1/login'), hasLength(1));
    });

    testWidgets('the keyboard action submits the code', (tester) async {
      final server = enrolled()
        ..json('POST', '/api/v1/login/mfa', _sessionBody());
      await toCodeStep(tester, server);
      await _type(tester, 'mfa-code', '123456');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settleScreen(tester);
      expect(server.requestsTo('/api/v1/login/mfa'), hasLength(1));
    });

    testWidgets('a pasted code loses spaces and hyphens', (tester) async {
      await toCodeStep(tester, enrolled());
      await _type(tester, 'mfa-code', '123 456');
      expect(field(tester, 'mfa-code').controller!.text, '123456');
      await _type(tester, 'mfa-code', '123-456');
      expect(field(tester, 'mfa-code').controller!.text, '123456');
    });

    testWidgets('only digits are kept, at most six', (tester) async {
      await toCodeStep(tester, enrolled());
      await _type(tester, 'mfa-code', 'ab12cd34ef56gh789');
      expect(field(tester, 'mfa-code').controller!.text, '123456');
    });

    testWidgets('does not send an empty or short code', (tester) async {
      final server = enrolled();
      await toCodeStep(tester, server);
      await _tapKey(tester, 'sign-in-submit');
      expect(
        find.text('Enter the 6-digit code from your authenticator app.'),
        findsOneWidget,
      );
      await _type(tester, 'mfa-code', '12345');
      await _tapKey(tester, 'sign-in-submit');
      expect(server.requestsTo('/api/v1/login/mfa'), isEmpty);
    });

    testWidgets('a wrong code is shown as the server words it and can be '
        'retried on the same challenge', (tester) async {
      final server = enrolled()
        ..json(
          'POST',
          '/api/v1/login/mfa',
          _error(
            'invalid_code',
            'That code is not right. Check that your phone clock is set '
                'automatically.',
          ),
          status: 401,
        );
      final store = await toCodeStep(tester, server);
      await _type(tester, 'mfa-code', '000000');
      await _tapKey(tester, 'sign-in-submit');

      expect(find.textContaining('That code is not right.'), findsOneWidget);
      expect(find.byKey(const Key('mfa-code')), findsOneWidget);
      expect(await store.read(), isNull);

      server.json('POST', '/api/v1/login/mfa', _sessionBody());
      await _type(tester, 'mfa-code', '654321');
      await _tapKey(tester, 'sign-in-submit');
      final sent = server.requestsTo('/api/v1/login/mfa');
      expect(sent, hasLength(2));
      expect(_bodyOf(sent.last)['mfa_token'], 'chal-1');
      expect(find.text('That code is not right.'), findsNothing);
      expect(find.byType(TempoNavBar), findsOneWidget);
    });

    testWidgets('a lockout is shown as the server words it', (tester) async {
      final server = enrolled()
        ..json(
          'POST',
          '/api/v1/login/mfa',
          _error(
            'mfa_locked',
            'Too many wrong codes. Try again in 15 minutes.',
          ),
          status: 429,
          headers: {'retry-after': '900'},
        );
      await toCodeStep(tester, server);
      await _type(tester, 'mfa-code', '000000');
      await _tapKey(tester, 'sign-in-submit');
      expect(
        find.text('Too many wrong codes. Try again in 15 minutes.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('mfa-code')), findsOneWidget);
    });

    testWidgets('mfa_unavailable is shown as the server words it', (
      tester,
    ) async {
      final server = enrolled()
        ..json(
          'POST',
          '/api/v1/login/mfa',
          _error('mfa_unavailable', 'Two-step sign in is unavailable.'),
          status: 503,
        );
      await toCodeStep(tester, server);
      await _type(tester, 'mfa-code', '123456');
      await _tapKey(tester, 'sign-in-submit');
      expect(find.text('Two-step sign in is unavailable.'), findsOneWidget);
    });

    testWidgets('an expired challenge returns to the password step with a '
        'notice', (tester) async {
      final server = enrolled()
        ..json(
          'POST',
          '/api/v1/login/mfa',
          _error('mfa_challenge_expired', 'expired'),
          status: 401,
        );
      final store = await toCodeStep(tester, server);
      await _type(tester, 'mfa-code', '123456');
      await _tapKey(tester, 'sign-in-submit');

      expect(find.byKey(const Key('mfa-code')), findsNothing);
      expect(find.byKey(const Key('login-password')), findsOneWidget);
      expect(
        find.text(
          'That sign-in timed out. Enter your password again, then use the '
          'next code.',
        ),
        findsOneWidget,
      );
      expect(field(tester, 'login-password').controller!.text, isEmpty);
      expect(await store.read(), isNull);

      // A fresh password step asks for a fresh challenge.
      server.json(
        'POST',
        '/api/v1/login',
        challenge(token: 'chal-2'),
        status: 401,
      );
      server.json('POST', '/api/v1/login/mfa', _sessionBody());
      await _type(tester, 'login-password', 'correct horse');
      await _tapKey(tester, 'sign-in-submit');
      await _type(tester, 'mfa-code', '222222');
      await _tapKey(tester, 'sign-in-submit');
      expect(
        _bodyOf(server.requestsTo('/api/v1/login/mfa').last)['mfa_token'],
        'chal-2',
      );
      expect(find.byType(TempoNavBar), findsOneWidget);
    });

    testWidgets('an unreachable server keeps the code step, with no password '
        'asked again', (tester) async {
      final server = enrolled()
        ..json('POST', '/api/v1/login/mfa', _sessionBody());
      await toCodeStep(tester, server);
      await _type(tester, 'mfa-code', '123456');
      server.down = true;
      await _tapKey(tester, 'sign-in-submit');

      expect(find.text('Could not reach the server'), findsOneWidget);
      expect(find.byKey(const Key('mfa-code')), findsOneWidget);
      expect(find.byKey(const Key('login-password')), findsNothing);

      server.down = false;
      await _tapKey(tester, 'sign-in-submit');
      expect(find.byType(TempoNavBar), findsOneWidget);
      expect(server.requestsTo('/api/v1/login'), hasLength(1));
    });

    testWidgets('offers a backup code and goes back to the app code', (
      tester,
    ) async {
      final server = enrolled()
        ..json('POST', '/api/v1/login/mfa', _sessionBody());
      await toCodeStep(tester, server);
      await _type(tester, 'mfa-code', '123');
      await _tapKey(tester, 'mfa-toggle-backup');

      expect(find.byKey(const Key('mfa-code')), findsNothing);
      expect(find.byKey(const Key('mfa-backup-code')), findsOneWidget);
      expect(find.text('Use an authenticator code'), findsOneWidget);

      await _tapKey(tester, 'mfa-toggle-backup');
      expect(find.byKey(const Key('mfa-backup-code')), findsNothing);
      expect(find.byKey(const Key('mfa-code')), findsOneWidget);
      // What was typed in one form is not carried into the other.
      expect(field(tester, 'mfa-code').controller!.text, isEmpty);
    });

    testWidgets('signs in with a backup code', (tester) async {
      final server = enrolled()
        ..json('POST', '/api/v1/login/mfa', _sessionBody(token: 'tok-b'));
      final store = await toCodeStep(tester, server);
      await _tapKey(tester, 'mfa-toggle-backup');
      await _type(tester, 'mfa-backup-code', 'abcde-fghjk-mnpqr-stvwx');
      await _tapKey(tester, 'sign-in-submit');

      final body = _bodyOf(server.requestsTo('/api/v1/login/mfa').single);
      expect(body['backup_code'], 'abcde-fghjk-mnpqr-stvwx');
      expect(body.containsKey('code'), isFalse);
      expect(body['mfa_token'], 'chal-1');
      expect((await store.read())?.token, 'tok-b');
    });

    testWidgets('does not send an empty backup code', (tester) async {
      final server = enrolled();
      await toCodeStep(tester, server);
      await _tapKey(tester, 'mfa-toggle-backup');
      await _tapKey(tester, 'sign-in-submit');
      expect(find.text('Enter one of your backup codes.'), findsOneWidget);
      expect(server.requestsTo('/api/v1/login/mfa'), isEmpty);
    });

    testWidgets('a used backup code is shown as the server words it', (
      tester,
    ) async {
      final server = enrolled()
        ..json(
          'POST',
          '/api/v1/login/mfa',
          _error('invalid_code', 'That backup code is not valid.'),
          status: 401,
        );
      await toCodeStep(tester, server);
      await _tapKey(tester, 'mfa-toggle-backup');
      await _type(tester, 'mfa-backup-code', 'USED-CODE');
      await _tapKey(tester, 'sign-in-submit');
      expect(find.text('That backup code is not valid.'), findsOneWidget);
      expect(find.byKey(const Key('mfa-backup-code')), findsOneWidget);
    });

    testWidgets('shows progress and cannot be sent twice while waiting', (
      tester,
    ) async {
      final server = enrolled()
        ..json(
          'POST',
          '/api/v1/login/mfa',
          _sessionBody(),
          delay: const Duration(seconds: 2),
        );
      await toCodeStep(tester, server);
      await _type(tester, 'mfa-code', '123456');
      await tester.tap(find.byKey(const Key('sign-in-submit')));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(field(tester, 'mfa-code').enabled, isFalse);
      await tester.tap(find.byKey(const Key('sign-in-submit')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await settleScreen(tester);
      expect(server.requestsTo('/api/v1/login/mfa'), hasLength(1));
    });

    testWidgets('going back drops the challenge and asks for the password', (
      tester,
    ) async {
      final server = enrolled();
      await toCodeStep(tester, server);
      await _type(tester, 'mfa-code', '123456');
      await _tapKey(tester, 'mfa-cancel');

      expect(find.byKey(const Key('mfa-code')), findsNothing);
      expect(find.byKey(const Key('login-password')), findsOneWidget);
      expect(field(tester, 'login-password').controller!.text, isEmpty);
      await _tapKey(tester, 'sign-in-submit');
      expect(find.text('Enter a username and a password.'), findsOneWidget);
    });

    testWidgets('the code step offers no setup or invite links', (
      tester,
    ) async {
      await toCodeStep(tester, enrolled());
      expect(find.byKey(const Key('go-setup')), findsNothing);
      expect(find.byKey(const Key('go-register')), findsNothing);
    });

    testWidgets('an old server message with no challenge is shown as is', (
      tester,
    ) async {
      final server = _newServer()
        ..json(
          'POST',
          '/api/v1/login',
          _error('mfa_required', mfaMessage),
          status: 401,
        );
      await toCodeStep(tester, server);
      expect(find.text(mfaMessage), findsOneWidget);
      expect(find.byKey(const Key('login-password')), findsOneWidget);
      expect(find.byKey(const Key('mfa-code')), findsNothing);
    });

    testWidgets('an account without two-step sees no code step', (
      tester,
    ) async {
      final server = _newServer()
        ..json('POST', '/api/v1/login', _sessionBody());
      await toCodeStep(tester, server);
      expect(find.byKey(const Key('mfa-code')), findsNothing);
      expect(find.byType(TempoNavBar), findsOneWidget);
      expect(server.requestsTo('/api/v1/login/mfa'), isEmpty);
    });

    testWidgets('a wrong password on an account with two-step is the usual '
        'error', (tester) async {
      final server = _newServer()
        ..json(
          'POST',
          '/api/v1/login',
          _error('invalid_credentials', 'invalid username or password'),
          status: 401,
        );
      await toCodeStep(tester, server);
      expect(find.text('invalid username or password'), findsOneWidget);
      expect(find.byKey(const Key('mfa-code')), findsNothing);
    });
  });
}
