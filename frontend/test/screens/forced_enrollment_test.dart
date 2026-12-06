import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/main.dart' show HomeScreen, ServerGate;
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/auth/mfa_ports.dart';
import 'package:tempo/src/auth/session.dart';
import 'package:tempo/src/auth/session_store.dart';
import 'package:tempo/src/views/login.dart';
import 'package:tempo/src/views/two_step.dart';

import '../support/screen_harness.dart';

/// The forced enrollment screen: an administrator whose server requires
/// two-step verification is held on the setup until it is done. The fake
/// server restricts as the real one does (backend/internal/api/mfa_policy.go):
/// everything but the status, the setup, /me and /logout answers
/// `403 mfa_enrollment_required` while the policy is on and the admin has not
/// set it up.

const _admin = Session(token: 'tok-ada', username: 'ada', role: 'admin');
const _member = Session(token: 'tok-sam', username: 'sam', role: 'user');
const _secret = 'JBSWY3DPEHPK3PXP';
const _uri = 'otpauth://totp/Tempo:ada?secret=$_secret&issuer=Tempo';
final _backup = [
  for (var i = 1; i <= 10; i++) 'CODE${i.toString().padLeft(2, '0')}-ABCD-EFGH',
];

class _Call {
  _Call(this.method, this.path, this.body, this.auth);
  final String method;
  final String path;
  final Map<String, dynamic> body;
  final String? auth;
}

class _Server {
  /// The operator's switch.
  bool policy = true;
  bool enabled = false;
  final calls = <_Call>[];
  final queued = <String, List<Future<http.Response> Function()>>{};
  Completer<void>? statusGate;

  Iterable<_Call> to(String path) => calls.where((c) => c.path == path);

  bool get restricted => policy && !enabled;

  /// Library calls, those that are not the setup, status, /me or /logout.
  Iterable<_Call> get appCalls => calls.where(
    (c) =>
        !c.path.startsWith('/api/v1/me/mfa') &&
        c.path != '/api/v1/logout' &&
        c.path != '/api/v1/login',
  );

  void next(String path, http.Response Function() reply) =>
      (queued[path] ??= []).add(() async => reply());

  void nextThrow(String path, Object error) =>
      (queued[path] ??= []).add(() async => throw error);

  Future<http.Response> call(http.Request req) async {
    final body = req.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(req.body) as Map<String, dynamic>;
    calls.add(
      _Call(req.method, req.url.path, body, req.headers['authorization']),
    );
    final q = queued[req.url.path];
    if (q != null && q.isNotEmpty) return q.removeAt(0)();
    switch ('${req.method} ${req.url.path}') {
      case 'GET /api/v1/me/mfa':
        final gate = statusGate;
        if (gate != null) await gate.future;
        return jsonResponse({
          'enabled': enabled,
          'enabled_at': enabled ? '2026-12-06T10:30:00Z' : null,
          'backup_codes_remaining': enabled ? 10 : 0,
          'required': policy,
          'enrollment_required': restricted,
        });
      case 'POST /api/v1/me/mfa/enroll':
        return jsonResponse({
          'secret': _secret,
          'uri': _uri,
          'expires_at': '2026-12-06T10:15:00Z',
        });
      case 'POST /api/v1/me/mfa/enroll/confirm':
        enabled = true;
        return jsonResponse({'backup_codes': _backup});
      case 'POST /api/v1/logout':
        return http.Response('', 204);
      case 'POST /api/v1/login':
        return jsonResponse({
          'token': 'tok-ada',
          'expires_at': '2027-01-04T00:00:00Z',
          'user': {
            'id': 1,
            'username': 'ada',
            'role': 'admin',
            'mfa_enabled': enabled,
            if (restricted) 'mfa_enrollment_required': true,
          },
        });
    }
    if (restricted) {
      return _err(
        403,
        'mfa_enrollment_required',
        'Administrator accounts must use two-step verification. Set it up to '
            'continue.',
      );
    }
    return jsonResponse(<Object>[]);
  }
}

http.Response _err(
  int status,
  String code,
  String message, {
  Map<String, String> headers = const {},
}) => http.Response(
  jsonEncode({
    'error': {'code': code, 'message': message},
  }),
  status,
  headers: headers,
);

class _Launcher implements AuthenticatorLauncher {
  final opened = <String>[];

  @override
  Future<bool> open(String link) async {
    opened.add(link);
    return true;
  }
}

class _Secure implements SecureScreen {
  final states = <bool>[];
  bool get on => states.isNotEmpty && states.last;

  @override
  Future<void> set(bool on) async => states.add(on);
}

late _Server _server;
late _Launcher _launcher;
late _Secure _secure;
late MemorySessionStore _store;
String? _clipboard;

void _test(String name, Future<void> Function(WidgetTester tester) body) {
  clientTestWidgets(name, (tester) async {
    _server = _Server();
    _launcher = _Launcher();
    _secure = _Secure();
    _clipboard = null;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          _clipboard = (call.arguments as Map)['text'] as String?;
        } else if (call.method == 'Clipboard.getData') {
          return <String, dynamic>{'text': _clipboard};
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    return body(tester);
  }, respond: (req) => _server.call(req));
}

/// Opens the app on the server gate, as a launch with [session] saved.
Future<void> _launch(WidgetTester tester, {Session? session = _admin}) async {
  SharedPreferences.setMockInitialValues({});
  setPhone(tester);
  _store = MemorySessionStore(session);
  await tester.pumpWidget(
    host(
      const ServerGate(),
      overrides: [
        initialSessionProvider.overrideWithValue(session),
        sessionStoreProvider.overrideWithValue(_store),
        authenticatorLauncherProvider.overrideWithValue(_launcher),
        secureScreenProvider.overrideWithValue(_secure),
      ],
    ),
  );
  await settleScreen(tester);
}

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(Key(key));
  if (f.evaluate().isEmpty) await tester.scrollUntilVisible(f, 200);
  await tester.ensureVisible(f);
  await tester.tap(f);
  await settleScreen(tester);
}

Future<void> _type(WidgetTester tester, String key, String text) async {
  final f = find.byKey(Key(key));
  await tester.ensureVisible(f);
  await tester.enterText(f, text);
  await tester.pump();
}

Finder _k(String key) => find.byKey(Key(key));

Finder get _forced => _k('forced-enrollment');
Finder get _library => find.byType(HomeScreen);

String _shown(WidgetTester tester, String key) =>
    (tester.widget(_k(key)) as Text).data!;

Future<void> _toKeyStep(WidgetTester tester) async {
  await _type(tester, 'two-step-password', 'hunter2');
  await _tap(tester, 'two-step-password-submit');
}

Future<void> _toBackupCodes(WidgetTester tester) async {
  await _toKeyStep(tester);
  await _type(tester, 'two-step-code', '123456');
  await _tap(tester, 'two-step-confirm');
}

Future<void> _resume(WidgetTester tester) async {
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
  await settleScreen(tester);
}

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  group('when the screen appears', () {
    _test('a saved admin session whose first call is refused lands on it', (
      tester,
    ) async {
      await _launch(tester);
      expect(_forced, findsOneWidget);
      expect(_library, findsNothing);
      // The status is what opens the setup, and it is sent with the session.
      expect(_server.to('/api/v1/me/mfa').first.auth, 'Bearer tok-ada');
      expect(_k('two-step-password'), findsOneWidget);
    });

    _test('it says plainly why', (tester) async {
      await _launch(tester);
      expect(find.text('Set up two-step verification'), findsOneWidget);
      final why = _shown(tester, 'forced-enrollment-why');
      expect(why, contains('administrator'));
      expect(why, contains('requires'));
      expect(why, contains('sign out'));
      expect(why, isNot(contains('—')));
    });

    _test('a sign-in reply that says it is required lands on it at once', (
      tester,
    ) async {
      await _launch(tester, session: null);
      await _type(tester, 'login-username', 'ada');
      await _type(tester, 'login-password', 'hunter2');
      await _tap(tester, 'sign-in-submit');
      expect(_forced, findsOneWidget);
      expect(_library, findsNothing);
      expect(
        _server.appCalls,
        isEmpty,
        reason: 'the library is never asked for, so nothing is refused first',
      );
    });

    _test('the sign-in reply of a member is not trusted to restrict', (
      tester,
    ) async {
      _server.policy = false;
      _server.next(
        '/api/v1/login',
        () => jsonResponse({
          'token': 'tok-sam',
          'expires_at': '2027-01-04T00:00:00Z',
          'user': {
            'id': 2,
            'username': 'sam',
            'role': 'user',
            'mfa_enrollment_required': true,
          },
        }),
      );
      await _launch(tester, session: null);
      await _type(tester, 'login-username', 'sam');
      await _type(tester, 'login-password', 'hunter2');
      await _tap(tester, 'sign-in-submit');
      expect(_forced, findsNothing);
      expect(_library, findsOneWidget);
    });

    _test('a member never sees it, even if a call is refused that way', (
      tester,
    ) async {
      _server.policy = true;
      await _launch(tester, session: _member);
      expect(_forced, findsNothing);
      expect(_library, findsOneWidget);
      expect(_server.to('/api/v1/me/mfa'), isEmpty);
    });

    _test('an account the policy does not touch sees no change', (
      tester,
    ) async {
      _server.policy = false;
      await _launch(tester);
      expect(_forced, findsNothing);
      expect(_library, findsOneWidget);
      expect(_server.to('/api/v1/me/mfa'), isEmpty);
    });

    _test('an admin who already set it up sees no change', (tester) async {
      _server.enabled = true;
      await _launch(tester);
      expect(_forced, findsNothing);
      expect(_library, findsOneWidget);
    });

    _test('a policy turned on while the admin is using the app lands on it', (
      tester,
    ) async {
      _server.policy = false;
      await _launch(tester);
      expect(_library, findsOneWidget);
      _server.policy = true;
      // The next refused call, from anywhere in the app, is the signal.
      final context = tester.element(_library);
      final container = ProviderScope.containerOf(context);
      final auth = container.read(authProvider.notifier);
      auth.requireEnrollment(auth.token!);
      await settleScreen(tester);
      expect(_forced, findsOneWidget);
      expect(_library, findsNothing);
    });
  });

  group('over what is open', () {
    _test('a page open over the library is closed so the setup shows', (
      tester,
    ) async {
      _server.policy = false;
      await _launch(tester);
      Navigator.of(tester.element(_library)).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('An album page')),
        ),
      );
      await settleScreen(tester);
      expect(find.text('An album page'), findsOneWidget);
      _server.policy = true;
      final auth = ProviderScope.containerOf(
        tester.element(find.text('An album page')),
      ).read(authProvider.notifier);
      auth.requireEnrollment(auth.token!);
      await settleScreen(tester, rounds: 14);
      expect(find.text('An album page'), findsNothing);
      expect(_forced, findsOneWidget);
    });
  });

  group('it cannot be dismissed', () {
    _test('the system back button leaves it where it is', (tester) async {
      await _launch(tester);
      await tester.binding.handlePopRoute();
      await settleScreen(tester);
      expect(_forced, findsOneWidget);
      expect(_library, findsNothing);
    });

    _test('there is no back arrow and no cancel', (tester) async {
      await _launch(tester);
      expect(find.byTooltip('Back'), findsNothing);
      expect(_k('two-step-cancel'), findsNothing);
    });

    _test('every step keeps it: key, and backup codes before the box', (
      tester,
    ) async {
      await _launch(tester);
      await _toKeyStep(tester);
      await tester.binding.handlePopRoute();
      await settleScreen(tester);
      expect(_forced, findsOneWidget);
      expect(_k('two-step-secret'), findsOneWidget);
      await _type(tester, 'two-step-code', '123456');
      await _tap(tester, 'two-step-confirm');
      await tester.binding.handlePopRoute();
      await settleScreen(tester);
      expect(_forced, findsOneWidget);
      expect(_k('two-step-backup-codes'), findsOneWidget);
      expect(_library, findsNothing);
    });
  });

  group('the walk through', () {
    _test('password, key, code, backup codes, then the library', (
      tester,
    ) async {
      await _launch(tester);
      // Password.
      expect(
        tester.widget<TextField>(_k('two-step-password')).obscureText,
        isTrue,
      );
      await _type(tester, 'two-step-password', 'hunter2');
      await _tap(tester, 'two-step-password-submit');
      final enroll = _server.to('/api/v1/me/mfa/enroll').single;
      expect(enroll.body, {'password': 'hunter2'});
      expect(enroll.auth, 'Bearer tok-ada');
      // Key, with copy and open in an authenticator app.
      expect(_shown(tester, 'two-step-secret'), 'JBSW Y3DP EHPK 3PXP');
      expect(_secure.on, isTrue);
      await _tap(tester, 'two-step-copy-secret');
      expect(_clipboard, _secret);
      await _tap(tester, 'two-step-open-app');
      expect(_launcher.opened, [_uri]);
      // Confirm with a code.
      await _type(tester, 'two-step-code', '123456');
      await _tap(tester, 'two-step-confirm');
      expect(_server.to('/api/v1/me/mfa/enroll/confirm').single.body, {
        'code': '123456',
      });
      // Backup codes, shown once, behind the saved gate.
      expect(_k('two-step-backup-codes'), findsOneWidget);
      expect(find.textContaining('CODE01-ABCD-EFGH'), findsOneWidget);
      await tester.scrollUntilVisible(_k('two-step-done'), 200);
      expect(
        tester.widget<FilledButton>(_k('two-step-done')).onPressed,
        isNull,
      );
      await _tap(tester, 'two-step-copy-codes');
      expect(_clipboard, _backup.join('\n'));
      expect(_forced, findsOneWidget);
      await _tap(tester, 'two-step-saved');
      await _tap(tester, 'two-step-done');
      // Into the library, with no restart and no new sign-in.
      expect(_forced, findsNothing);
      expect(_library, findsOneWidget);
      expect(_server.to('/api/v1/login'), isEmpty);
      expect(_secure.on, isFalse);
      expect(_clipboard, '', reason: 'the copied codes leave the clipboard');
      final afterLibrary = _server.appCalls.last;
      expect(afterLibrary.auth, 'Bearer tok-ada');
    });

    _test('after it the library loads and nothing is refused any more', (
      tester,
    ) async {
      await _launch(tester);
      await _toBackupCodes(tester);
      await _tap(tester, 'two-step-saved');
      await _tap(tester, 'two-step-done');
      final before = _server.calls.length;
      await settleScreen(tester);
      expect(_library, findsOneWidget);
      expect(_server.calls.length, greaterThanOrEqualTo(before));
      expect(_server.restricted, isFalse);
      expect(_forced, findsNothing);
    });
  });

  group('wrong codes, lockout and expiry', () {
    _test('a wrong code is worded and the key stays', (tester) async {
      await _launch(tester);
      await _toKeyStep(tester);
      _server.next(
        '/api/v1/me/mfa/enroll/confirm',
        () => _err(401, 'invalid_code', 'That code is not right.'),
      );
      await _type(tester, 'two-step-code', '000000');
      await _tap(tester, 'two-step-confirm');
      expect(_shown(tester, 'two-step-error'), 'That code is not right.');
      expect(_k('two-step-secret'), findsOneWidget);
      expect(_forced, findsOneWidget);
      // The right one then goes through.
      await _type(tester, 'two-step-code', '123456');
      await _tap(tester, 'two-step-confirm');
      expect(_k('two-step-backup-codes'), findsOneWidget);
    });

    _test('a lockout says how long, and the screen stays', (tester) async {
      await _launch(tester);
      await _toKeyStep(tester);
      _server.next(
        '/api/v1/me/mfa/enroll/confirm',
        () => _err(
          429,
          'mfa_locked',
          'Too many wrong codes. Try again in 15 minutes.',
          headers: {'retry-after': '840'},
        ),
      );
      await _type(tester, 'two-step-code', '000000');
      await _tap(tester, 'two-step-confirm');
      expect(
        _shown(tester, 'two-step-error'),
        'Too many wrong codes. Try again in 14 minutes.',
      );
      expect(_forced, findsOneWidget);
      expect(_library, findsNothing);
    });

    _test('an enrollment that timed out goes back to the password', (
      tester,
    ) async {
      await _launch(tester);
      await _toKeyStep(tester);
      _server.next(
        '/api/v1/me/mfa/enroll/confirm',
        () => _err(
          409,
          'mfa_enrollment_expired',
          'The setup timed out. Start again.',
        ),
      );
      await _type(tester, 'two-step-code', '123456');
      await _tap(tester, 'two-step-confirm');
      expect(_k('two-step-password'), findsOneWidget);
      expect(
        _shown(tester, 'two-step-error'),
        'The setup timed out. Start again.',
      );
      expect(_k('two-step-secret'), findsNothing);
      expect(_forced, findsOneWidget);
      expect(_library, findsNothing);
    });

    _test('a wrong password is worded and stays on the password step', (
      tester,
    ) async {
      await _launch(tester);
      _server.next(
        '/api/v1/me/mfa/enroll',
        () => _err(401, 'invalid_credentials', 'Wrong username or password'),
      );
      await _type(tester, 'two-step-password', 'nope');
      await _tap(tester, 'two-step-password-submit');
      expect(_shown(tester, 'two-step-error'), 'Wrong username or password');
      expect(_k('two-step-password'), findsOneWidget);
      expect(_forced, findsOneWidget);
    });
  });

  group('offline', () {
    _test('the status failing says so, offers Retry, and sign out stays', (
      tester,
    ) async {
      _server.nextThrow('/api/v1/me/mfa', http.ClientException('refused'));
      await _launch(tester);
      expect(_forced, findsOneWidget);
      expect(find.text('Could not reach the server'), findsOneWidget);
      expect(_k('forced-enrollment-sign-out'), findsOneWidget);
      expect(_library, findsNothing);
      await tester.tap(find.text('Retry'));
      await settleScreen(tester);
      expect(_k('two-step-password'), findsOneWidget);
    });

    _test('offline at the password keeps what was typed and says so', (
      tester,
    ) async {
      await _launch(tester);
      _server.nextThrow('/api/v1/me/mfa/enroll', http.ClientException('x'));
      await _type(tester, 'two-step-password', 'hunter2');
      await _tap(tester, 'two-step-password-submit');
      expect(_shown(tester, 'two-step-error'), 'Could not reach the server');
      expect(_k('two-step-password'), findsOneWidget);
      await _tap(tester, 'two-step-password-submit');
      expect(_k('two-step-secret'), findsOneWidget);
    });

    _test('offline at the code keeps the key and lets the code be sent again', (
      tester,
    ) async {
      await _launch(tester);
      await _toKeyStep(tester);
      _server.nextThrow(
        '/api/v1/me/mfa/enroll/confirm',
        http.ClientException('x'),
      );
      await _type(tester, 'two-step-code', '123456');
      await _tap(tester, 'two-step-confirm');
      expect(_shown(tester, 'two-step-error'), 'Could not reach the server');
      expect(_k('two-step-secret'), findsOneWidget);
      await _tap(tester, 'two-step-confirm');
      expect(_k('two-step-backup-codes'), findsOneWidget);
    });
  });

  group('signing out', () {
    _test('is there from the first moment and ends the session', (
      tester,
    ) async {
      await _launch(tester);
      await _tap(tester, 'forced-enrollment-sign-out');
      expect(_forced, findsNothing);
      expect(_k('login-username'), findsOneWidget);
      expect(await _store.read(), isNull);
      expect(_server.to('/api/v1/logout').single.auth, 'Bearer tok-ada');
      expect(_library, findsNothing);
    });

    _test('is there at the key step too', (tester) async {
      await _launch(tester);
      await _toKeyStep(tester);
      await _tap(tester, 'forced-enrollment-sign-out');
      expect(_k('login-username'), findsOneWidget);
      expect(_secure.on, isFalse);
    });

    _test('with unsaved backup codes it asks first, and Stay keeps them', (
      tester,
    ) async {
      await _launch(tester);
      await _toBackupCodes(tester);
      await _tap(tester, 'forced-enrollment-sign-out');
      expect(find.text('Sign out without saving?'), findsOneWidget);
      await tester.tap(find.text('Stay'));
      await settleScreen(tester);
      expect(_forced, findsOneWidget);
      expect(_k('two-step-backup-codes'), findsOneWidget);
      expect(_server.to('/api/v1/logout'), isEmpty);
    });

    _test('with unsaved backup codes, signing out anyway does', (tester) async {
      await _launch(tester);
      await _toBackupCodes(tester);
      await _tap(tester, 'forced-enrollment-sign-out');
      await tester.tap(find.text('Sign out anyway'));
      await settleScreen(tester);
      expect(_k('login-username'), findsOneWidget);
      expect(await _store.read(), isNull);
      expect(_secure.on, isFalse);
    });

    _test('signing back in as the same admin finds it again', (tester) async {
      await _launch(tester);
      await _tap(tester, 'forced-enrollment-sign-out');
      await _type(tester, 'login-username', 'ada');
      await _type(tester, 'login-password', 'hunter2');
      await _tap(tester, 'sign-in-submit');
      expect(_forced, findsOneWidget);
    });
  });

  group('the policy changing under it', () {
    _test('switched off while it is open: leaving the app and coming back '
        'lets the admin in', (tester) async {
      await _launch(tester);
      expect(_forced, findsOneWidget);
      _server.policy = false;
      await _resume(tester);
      expect(_forced, findsNothing);
      expect(_library, findsOneWidget);
    });

    _test('switched off, Retry after a failed load lets the admin in', (
      tester,
    ) async {
      _server.nextThrow('/api/v1/me/mfa', http.ClientException('refused'));
      await _launch(tester);
      _server.policy = false;
      await tester.tap(find.text('Retry'));
      await settleScreen(tester);
      expect(_forced, findsNothing);
      expect(_library, findsOneWidget);
    });

    _test('switched off while a key is on screen, the walk goes on', (
      tester,
    ) async {
      await _launch(tester);
      await _toKeyStep(tester);
      _server.policy = false;
      await _resume(tester);
      // The person is mid-setup: it is not taken away from them.
      expect(_k('two-step-secret'), findsOneWidget);
      expect(_forced, findsOneWidget);
      await _type(tester, 'two-step-code', '123456');
      await _tap(tester, 'two-step-confirm');
      expect(_k('two-step-backup-codes'), findsOneWidget);
    });

    _test('already set up elsewhere: the screen lets the admin in', (
      tester,
    ) async {
      await _launch(tester);
      _server.enabled = true;
      _server.next(
        '/api/v1/me/mfa/enroll',
        () => _err(
          409,
          'mfa_already_enabled',
          'Two-step verification is already on.',
        ),
      );
      await _type(tester, 'two-step-password', 'hunter2');
      await _tap(tester, 'two-step-password-submit');
      expect(_forced, findsNothing);
      expect(_library, findsOneWidget);
    });
  });

  group('the app killed in the middle', () {
    _test('at the key: reopening starts the setup again, with no old key', (
      tester,
    ) async {
      await _launch(tester);
      await _toKeyStep(tester);
      expect(_k('two-step-secret'), findsOneWidget);
      // Killed: a new process, the session saved on the phone.
      await tester.pumpWidget(const SizedBox());
      await _launch(tester, session: await _store.read());
      expect(_forced, findsOneWidget);
      expect(_k('two-step-password'), findsOneWidget);
      expect(_k('two-step-secret'), findsNothing);
      expect(find.text(_secret), findsNothing);
    });

    _test('at the backup codes: they are not kept, the library opens, and '
        'Settings can make new ones', (tester) async {
      await _launch(tester);
      await _toBackupCodes(tester);
      await tester.pumpWidget(const SizedBox());
      await _launch(tester, session: await _store.read());
      expect(_forced, findsNothing);
      expect(_library, findsOneWidget);
      expect(find.textContaining('CODE01-ABCD-EFGH'), findsNothing);
    });
  });

  group('the Settings page is unchanged', () {
    _test('opened from Settings it has its back arrow and a Cancel', (
      tester,
    ) async {
      _server.policy = false;
      SharedPreferences.setMockInitialValues({});
      setPhone(tester);
      await tester.pumpWidget(
        host(
          const Scaffold(body: TwoStepPage()),
          overrides: [
            initialSessionProvider.overrideWithValue(_member),
            authenticatorLauncherProvider.overrideWithValue(_launcher),
            secureScreenProvider.overrideWithValue(_secure),
          ],
        ),
      );
      await settleScreen(tester);
      expect(_forced, findsNothing);
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(_k('two-step-turn-on'), findsOneWidget);
      expect(find.byType(LoginView), findsNothing);
    });
  });
}
