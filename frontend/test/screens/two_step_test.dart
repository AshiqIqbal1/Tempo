import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/auth/mfa_ports.dart';
import 'package:tempo/src/auth/session.dart';
import 'package:tempo/src/views/settings.dart';
import 'package:tempo/src/views/two_step.dart';

import '../support/screen_harness.dart';

/// Settings > Account > Two-step verification, against a fake server that
/// answers as the real one does (backend/internal/api/mfa.go).

const _session = Session(token: 'tok-sam', username: 'sam', role: 'user');
const _secret = 'JBSWY3DPEHPK3PXP';
const _uri = 'otpauth://totp/Tempo:sam?secret=$_secret&issuer=Tempo';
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
  bool enabled = false;
  int remaining = 10;
  final calls = <_Call>[];

  /// Answers for the next call to a path, in order, before the default one.
  final queued = <String, List<Future<http.Response> Function()>>{};

  Iterable<_Call> to(String path) => calls.where((c) => c.path == path);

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
        return jsonResponse({
          'enabled': enabled,
          'enabled_at': enabled ? '2026-12-01T10:30:00Z' : null,
          'backup_codes_remaining': enabled ? remaining : 0,
        });
      case 'POST /api/v1/me/mfa/enroll':
        return jsonResponse({
          'secret': _secret,
          'uri': _uri,
          'expires_at': '2026-12-06T10:15:00Z',
        });
      case 'POST /api/v1/me/mfa/enroll/confirm':
        enabled = true;
        remaining = 10;
        return jsonResponse({'backup_codes': _backup});
      case 'POST /api/v1/me/mfa/backup-codes':
        remaining = 10;
        return jsonResponse({'backup_codes': _backup});
      case 'POST /api/v1/me/mfa/disable':
        enabled = false;
        return http.Response('', 204);
    }
    return http.Response('not found', 404);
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
  bool result = true;
  final opened = <String>[];

  @override
  Future<bool> open(String link) async {
    opened.add(link);
    return result;
  }
}

class _Secure implements SecureScreen {
  final states = <bool>[];
  bool get on => states.isNotEmpty && states.last;

  @override
  Future<void> set(bool on) async => states.add(on);
}

String? _clipboard;

late _Server _server;
late _Launcher _launcher;
late _Secure _secure;

void _mockClipboard(WidgetTester tester) {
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
}

void _test(String name, Future<void> Function(WidgetTester tester) body) {
  clientTestWidgets(name, (tester) async {
    _server = _Server();
    _launcher = _Launcher();
    _secure = _Secure();
    _mockClipboard(tester);
    return body(tester);
  }, respond: (req) => _server.call(req));
}

Future<void> _open(WidgetTester tester, {Widget? home}) async {
  SharedPreferences.setMockInitialValues({});
  setPhone(tester);
  await tester.pumpWidget(
    host(
      home ?? const Scaffold(body: TwoStepPage()),
      overrides: [
        initialSessionProvider.overrideWithValue(_session),
        authenticatorLauncherProvider.overrideWithValue(_launcher),
        secureScreenProvider.overrideWithValue(_secure),
      ],
    ),
  );
  await settleScreen(tester);
}

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(Key(key));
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

Finder _text(String key) => find.byKey(Key(key));

/// The text of the widget under [key], or of the texts inside it.
String _shown(WidgetTester tester, String key) {
  final f = find.byKey(Key(key));
  final w = tester.widget(f);
  if (w is Text) return w.data ?? w.textSpan!.toPlainText();
  return tester
      .widgetList<Text>(find.descendant(of: f, matching: find.byType(Text)))
      .map((t) => t.data ?? '')
      .join(' ');
}

/// Off, through the password and the key, to the code field.
Future<void> _toKeyStep(WidgetTester tester) async {
  await _tap(tester, 'two-step-turn-on');
  await _type(tester, 'two-step-password', 'hunter2');
  await _tap(tester, 'two-step-password-submit');
}

Future<void> _toBackupCodes(WidgetTester tester) async {
  await _toKeyStep(tester);
  await _type(tester, 'two-step-code', '123456');
  await _tap(tester, 'two-step-confirm');
}

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  group('the Settings row', () {
    _test('Account has a Two-step verification row that opens the page', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      setPhone(tester);
      await tester.pumpWidget(
        host(
          const Scaffold(body: SettingsView()),
          overrides: [initialSessionProvider.overrideWithValue(_session)],
        ),
      );
      await settleScreen(tester);
      expect(
        _server.to('/api/v1/me/mfa'),
        isEmpty,
        reason: 'Settings itself does not read the status',
      );
      final row = find.byKey(const Key('settings-row-two-step'));
      await tester.scrollUntilVisible(row, 200);
      expect(
        find.descendant(
          of: find.byKey(const Key('settings-group-Account')),
          matching: find.text('Two-step verification'),
        ),
        findsOneWidget,
      );
      await tester.tap(row);
      await settleScreen(tester);
      expect(find.byType(TwoStepPage), findsOneWidget);
      expect(_server.to('/api/v1/me/mfa'), hasLength(1));
    });
  });

  group('the status', () {
    _test('off: says so and offers to turn it on', (tester) async {
      await _open(tester);
      expect(_server.calls.single.auth, 'Bearer tok-sam');
      expect(_shown(tester, 'two-step-status'), contains('off'));
      expect(_text('two-step-turn-on'), findsOneWidget);
      expect(_text('two-step-turn-off'), findsNothing);
    });

    _test('on: shows when, how many backup codes are left, and the actions', (
      tester,
    ) async {
      _server
        ..enabled = true
        ..remaining = 7;
      await _open(tester);
      expect(_shown(tester, 'two-step-status'), contains('on'));
      expect(find.textContaining('1 Dec 2026'), findsOneWidget);
      expect(find.textContaining('7 backup codes left'), findsOneWidget);
      expect(_text('two-step-low-codes'), findsNothing);
      expect(_text('two-step-regenerate'), findsOneWidget);
      expect(_text('two-step-turn-off'), findsOneWidget);
      expect(_text('two-step-turn-on'), findsNothing);
    });

    _test('3 or fewer backup codes left nudges to make new ones', (
      tester,
    ) async {
      _server
        ..enabled = true
        ..remaining = 3;
      await _open(tester);
      expect(_text('two-step-low-codes'), findsOneWidget);
    });

    _test('one backup code left reads in the singular', (tester) async {
      _server
        ..enabled = true
        ..remaining = 1;
      await _open(tester);
      expect(find.textContaining('1 backup code left'), findsOneWidget);
    });

    _test('offline: says so and Retry loads again', (tester) async {
      _server.nextThrow('/api/v1/me/mfa', http.ClientException('refused'));
      await _open(tester);
      expect(find.text('Could not reach the server'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await settleScreen(tester);
      expect(_shown(tester, 'two-step-status'), contains('off'));
    });
  });

  group('enrolling', () {
    _test('the password is asked for first, and sent', (tester) async {
      await _open(tester);
      await _tap(tester, 'two-step-turn-on');
      expect(_server.to('/api/v1/me/mfa/enroll'), isEmpty);
      final field = tester.widget<TextField>(_text('two-step-password'));
      expect(field.obscureText, isTrue);
      await _type(tester, 'two-step-password', 'hunter2');
      await _tap(tester, 'two-step-password-submit');
      final enroll = _server.to('/api/v1/me/mfa/enroll').single;
      expect(enroll.body, {'password': 'hunter2'});
      expect(enroll.auth, 'Bearer tok-sam');
    });

    _test('an empty password is refused before any request', (tester) async {
      await _open(tester);
      await _tap(tester, 'two-step-turn-on');
      await _tap(tester, 'two-step-password-submit');
      expect(find.text('Enter your password.'), findsOneWidget);
      expect(_server.to('/api/v1/me/mfa/enroll'), isEmpty);
    });

    _test('a wrong password shows the server\'s message and stays', (
      tester,
    ) async {
      _server.next(
        '/api/v1/me/mfa/enroll',
        () => _err(401, 'invalid_credentials', 'The password is not correct.'),
      );
      await _open(tester);
      await _tap(tester, 'two-step-turn-on');
      await _type(tester, 'two-step-password', 'nope');
      await _tap(tester, 'two-step-password-submit');
      expect(find.text('The password is not correct.'), findsOneWidget);
      expect(_text('two-step-password'), findsOneWidget);
      expect(_text('two-step-secret'), findsNothing);
    });

    _test('the key is shown in groups of four, with its actions', (
      tester,
    ) async {
      await _open(tester);
      await _toKeyStep(tester);
      expect(_shown(tester, 'two-step-secret'), 'JBSW Y3DP EHPK 3PXP');
      expect(_text('two-step-copy-secret'), findsOneWidget);
      expect(_text('two-step-open-app'), findsOneWidget);
      expect(find.text('Open in authenticator app'), findsOneWidget);
      expect(find.textContaining('QR'), findsNothing, reason: 'no QR in v1');
      expect(find.textContaining('signs you out'), findsOneWidget);
    });

    _test('Copy puts the key, without spaces, on the clipboard', (
      tester,
    ) async {
      await _open(tester);
      await _toKeyStep(tester);
      await _tap(tester, 'two-step-copy-secret');
      expect(_clipboard, _secret);
      expect(find.text('Key copied'), findsOneWidget);
    });

    _test('a copied key leaves the clipboard after a minute', (tester) async {
      await _open(tester);
      await _toKeyStep(tester);
      await _tap(tester, 'two-step-copy-secret');
      await tester.pump(const Duration(seconds: 59));
      expect(_clipboard, _secret);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(_clipboard, '');
    });

    _test('something copied since is not wiped', (tester) async {
      await _open(tester);
      await _toKeyStep(tester);
      await _tap(tester, 'two-step-copy-secret');
      _clipboard = 'the person copied something else';
      await tester.pump(const Duration(seconds: 61));
      await tester.pump();
      expect(_clipboard, 'the person copied something else');
    });

    _test('Open in authenticator app launches the link', (tester) async {
      await _open(tester);
      await _toKeyStep(tester);
      await _tap(tester, 'two-step-open-app');
      expect(_launcher.opened, [_uri]);
      expect(_text('two-step-launch-note'), findsNothing);
    });

    _test('with no app to take it, says so and points at the key', (
      tester,
    ) async {
      _launcher.result = false;
      await _open(tester);
      await _toKeyStep(tester);
      await _tap(tester, 'two-step-open-app');
      expect(_launcher.opened, hasLength(1));
      final note = _shown(tester, 'two-step-launch-note');
      expect(note, contains('No authenticator app'));
      expect(note, contains('copy the key'));
    });

    _test('the code field is numeric, plain and limited to 6 digits', (
      tester,
    ) async {
      await _open(tester);
      await _toKeyStep(tester);
      final field = tester.widget<TextField>(_text('two-step-code'));
      expect(field.keyboardType, TextInputType.number);
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
      await _type(tester, 'two-step-code', '123 456');
      expect(
        tester.widget<TextField>(_text('two-step-code')).controller!.text,
        '123456',
      );
      await _type(tester, 'two-step-code', '123-456789');
      expect(
        tester.widget<TextField>(_text('two-step-code')).controller!.text,
        '123456',
      );
      await _type(tester, 'two-step-code', '١٢٣٤٥٦');
      expect(
        tester.widget<TextField>(_text('two-step-code')).controller!.text,
        isEmpty,
        reason: 'Arabic-Indic digits are not valid digits',
      );
    });

    _test('a short code is refused before any request', (tester) async {
      await _open(tester);
      await _toKeyStep(tester);
      await _type(tester, 'two-step-code', '123');
      await _tap(tester, 'two-step-confirm');
      expect(
        find.text('Enter the 6-digit code from your authenticator app.'),
        findsOneWidget,
      );
      expect(_server.to('/api/v1/me/mfa/enroll/confirm'), isEmpty);
    });

    _test('a wrong code shows the server\'s words and keeps the key', (
      tester,
    ) async {
      _server.next(
        '/api/v1/me/mfa/enroll/confirm',
        () => _err(
          401,
          'invalid_code',
          "That code is not right. Check that your phone's clock is set automatically, then try the next code.",
        ),
      );
      await _open(tester);
      await _toKeyStep(tester);
      await _type(tester, 'two-step-code', '000000');
      await _tap(tester, 'two-step-confirm');
      expect(
        find.textContaining("phone's clock is set automatically"),
        findsOneWidget,
      );
      expect(_shown(tester, 'two-step-secret'), 'JBSW Y3DP EHPK 3PXP');
      expect(
        _server.to('/api/v1/me/mfa/enroll'),
        hasLength(1),
        reason: 'the same key is kept, not a new one',
      );
      // And the next code is accepted.
      await _type(tester, 'two-step-code', '123456');
      await _tap(tester, 'two-step-confirm');
      expect(_text('two-step-backup-codes'), findsOneWidget);
    });

    _test('locked: says how long to wait, from Retry-After', (tester) async {
      _server.next(
        '/api/v1/me/mfa/enroll/confirm',
        () => _err(
          429,
          'mfa_locked',
          'Too many wrong codes. Try again in 15 minutes.',
          headers: {'retry-after': '840'},
        ),
      );
      await _open(tester);
      await _toKeyStep(tester);
      await _type(tester, 'two-step-code', '000000');
      await _tap(tester, 'two-step-confirm');
      expect(
        find.text('Too many wrong codes. Try again in 14 minutes.'),
        findsOneWidget,
      );
      expect(_text('two-step-secret'), findsOneWidget);
    });

    _test('locked with less than a minute to wait says seconds', (
      tester,
    ) async {
      _server.next(
        '/api/v1/me/mfa/enroll/confirm',
        () => _err(429, 'mfa_locked', 'x', headers: {'retry-after': '45'}),
      );
      await _open(tester);
      await _toKeyStep(tester);
      await _type(tester, 'two-step-code', '000000');
      await _tap(tester, 'two-step-confirm');
      expect(
        find.text('Too many wrong codes. Try again in 45 seconds.'),
        findsOneWidget,
      );
    });

    _test('locked without Retry-After falls back to the server\'s message', (
      tester,
    ) async {
      _server.next(
        '/api/v1/me/mfa/enroll/confirm',
        () => _err(
          429,
          'mfa_locked',
          'Too many wrong codes. Try again in 15 minutes.',
        ),
      );
      await _open(tester);
      await _toKeyStep(tester);
      await _type(tester, 'two-step-code', '000000');
      await _tap(tester, 'two-step-confirm');
      expect(
        find.text('Too many wrong codes. Try again in 15 minutes.'),
        findsOneWidget,
      );
    });

    _test('an expired setup goes back to the password with the reason', (
      tester,
    ) async {
      _server.next(
        '/api/v1/me/mfa/enroll/confirm',
        () => _err(
          409,
          'mfa_enrollment_expired',
          'The setup timed out. Start again to get a new key.',
        ),
      );
      await _open(tester);
      await _toKeyStep(tester);
      await _type(tester, 'two-step-code', '123456');
      await _tap(tester, 'two-step-confirm');
      expect(
        find.text('The setup timed out. Start again to get a new key.'),
        findsOneWidget,
      );
      expect(_text('two-step-password'), findsOneWidget);
      expect(_text('two-step-secret'), findsNothing);
      expect(find.text('JBSW Y3DP EHPK 3PXP'), findsNothing);
    });

    _test('no pending setup goes back to the password the same way', (
      tester,
    ) async {
      _server.next(
        '/api/v1/me/mfa/enroll/confirm',
        () => _err(
          409,
          'mfa_no_pending_enrollment',
          'Start setting up two-step verification first to get a key.',
        ),
      );
      await _open(tester);
      await _toKeyStep(tester);
      await _type(tester, 'two-step-code', '123456');
      await _tap(tester, 'two-step-confirm');
      expect(_text('two-step-password'), findsOneWidget);
      expect(find.textContaining('Start setting up'), findsOneWidget);
    });

    _test('already on (set up on another phone) shows the status', (
      tester,
    ) async {
      _server.next('/api/v1/me/mfa/enroll/confirm', () {
        _server.enabled = true;
        return _err(
          409,
          'mfa_already_enabled',
          'Two-step verification is already on for this account.',
        );
      });
      await _open(tester);
      await _toKeyStep(tester);
      await _type(tester, 'two-step-code', '123456');
      await _tap(tester, 'two-step-confirm');
      expect(_shown(tester, 'two-step-status'), contains('on'));
      expect(find.text('JBSW Y3DP EHPK 3PXP'), findsNothing);
    });

    _test('already on when starting shows the status too', (tester) async {
      _server.next('/api/v1/me/mfa/enroll', () {
        _server.enabled = true;
        return _err(
          409,
          'mfa_already_enabled',
          'Two-step verification is already on for this account.',
        );
      });
      await _open(tester);
      await _tap(tester, 'two-step-turn-on');
      await _type(tester, 'two-step-password', 'pw');
      await _tap(tester, 'two-step-password-submit');
      expect(_shown(tester, 'two-step-status'), contains('on'));
    });

    _test('offline while confirming keeps the key, and a retry works', (
      tester,
    ) async {
      _server.nextThrow(
        '/api/v1/me/mfa/enroll/confirm',
        http.ClientException('refused'),
      );
      await _open(tester);
      await _toKeyStep(tester);
      await _type(tester, 'two-step-code', '123456');
      await _tap(tester, 'two-step-confirm');
      expect(find.textContaining('Could not reach the server'), findsOneWidget);
      expect(_shown(tester, 'two-step-secret'), 'JBSW Y3DP EHPK 3PXP');
      expect(
        tester.widget<TextField>(_text('two-step-code')).controller!.text,
        '123456',
      );
      await _tap(tester, 'two-step-confirm');
      expect(_text('two-step-backup-codes'), findsOneWidget);
    });

    _test('offline while starting keeps the password step', (tester) async {
      _server.nextThrow(
        '/api/v1/me/mfa/enroll',
        http.ClientException('refused'),
      );
      await _open(tester);
      await _tap(tester, 'two-step-turn-on');
      await _type(tester, 'two-step-password', 'pw');
      await _tap(tester, 'two-step-password-submit');
      expect(find.textContaining('Could not reach the server'), findsOneWidget);
      await _tap(tester, 'two-step-password-submit');
      expect(_text('two-step-secret'), findsOneWidget);
    });

    _test('a second tap while busy sends one request', (tester) async {
      final gate = Completer<http.Response>();
      _server.queued['/api/v1/me/mfa/enroll'] = [() => gate.future];
      await _open(tester);
      await _tap(tester, 'two-step-turn-on');
      await _type(tester, 'two-step-password', 'pw');
      await tester.tap(_text('two-step-password-submit'));
      await tester.pump();
      await tester.tap(_text('two-step-password-submit'), warnIfMissed: false);
      await tester.pump();
      gate.complete(jsonResponse({'secret': _secret, 'uri': _uri}));
      await settleScreen(tester);
      expect(_server.to('/api/v1/me/mfa/enroll'), hasLength(1));
    });

    _test('Start over throws the key away and asks for the password again', (
      tester,
    ) async {
      await _open(tester);
      await _toKeyStep(tester);
      await _tap(tester, 'two-step-start-over');
      expect(_text('two-step-password'), findsOneWidget);
      expect(
        tester.widget<TextField>(_text('two-step-password')).controller!.text,
        isEmpty,
      );
      expect(find.text('JBSW Y3DP EHPK 3PXP'), findsNothing);
    });
  });

  group('the backup codes', () {
    _test('are shown once, all ten, after a good code', (tester) async {
      await _open(tester);
      await _toBackupCodes(tester);
      expect(_server.to('/api/v1/me/mfa/enroll/confirm').single.body, {
        'code': '123456',
      });
      for (final c in _backup) {
        expect(find.text(c), findsOneWidget, reason: c);
      }
      expect(_text('two-step-secret'), findsNothing);
      expect(find.textContaining('only this one time'), findsOneWidget);
    });

    _test('Done waits for the saved box', (tester) async {
      await _open(tester);
      await _toBackupCodes(tester);
      expect(
        tester.widget<FilledButton>(_text('two-step-done')).onPressed,
        isNull,
      );
      await _tap(tester, 'two-step-saved');
      expect(
        tester.widget<FilledButton>(_text('two-step-done')).onPressed,
        isNotNull,
      );
    });

    _test('Back does not leave before they are saved', (tester) async {
      await _open(
        tester,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              key: const Key('go'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const TwoStepPage()),
              ),
              child: const Text('go'),
            ),
          ),
        ),
      );
      await _tap(tester, 'go');
      await _toBackupCodes(tester);
      await tester.binding.handlePopRoute();
      await settleScreen(tester);
      expect(_text('two-step-backup-codes'), findsOneWidget);
      expect(_text('two-step-error'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await settleScreen(tester);
      expect(_text('two-step-backup-codes'), findsOneWidget);
      await _tap(tester, 'two-step-saved');
      await _tap(tester, 'two-step-done');
      await tester.tap(find.byTooltip('Back'));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(TwoStepPage), findsNothing);
    });

    _test('Copy puts all ten on the clipboard, one a line', (tester) async {
      await _open(tester);
      await _toBackupCodes(tester);
      await _tap(tester, 'two-step-copy-codes');
      expect(_clipboard, _backup.join('\n'));
    });

    _test('Done hides them, empties our copy and shows the status', (
      tester,
    ) async {
      await _open(tester);
      await _toBackupCodes(tester);
      await _tap(tester, 'two-step-copy-codes');
      await _tap(tester, 'two-step-saved');
      await _tap(tester, 'two-step-done');
      expect(find.text(_backup.first), findsNothing);
      expect(_clipboard, '');
      expect(_shown(tester, 'two-step-status'), contains('on'));
      expect(
        _server.to('/api/v1/me/mfa'),
        hasLength(2),
        reason: 'status is read again',
      );
    });

    _test('leaving the page empties a copied key too', (tester) async {
      await _open(tester);
      await _toKeyStep(tester);
      await _tap(tester, 'two-step-copy-secret');
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(_clipboard, '');
    });

    _test(
      'the confirm reply lost to the network: the status then offers new codes',
      (tester) async {
        await _open(tester);
        await _toKeyStep(tester);
        _server.enabled = true; // the server did turn it on
        _server.nextThrow(
          '/api/v1/me/mfa/enroll/confirm',
          http.ClientException('dropped'),
        );
        await _type(tester, 'two-step-code', '123456');
        await _tap(tester, 'two-step-confirm');
        expect(
          find.textContaining('Could not reach the server'),
          findsOneWidget,
        );
        // Leaving and coming back reads the truth: on, with the regenerate action.
        await _tap(tester, 'two-step-start-over');
        await _type(tester, 'two-step-password', 'pw');
        _server.next(
          '/api/v1/me/mfa/enroll',
          () => _err(409, 'mfa_already_enabled', 'on'),
        );
        await _tap(tester, 'two-step-password-submit');
        expect(_text('two-step-regenerate'), findsOneWidget);
      },
    );
  });

  group('secrets stay off the screen capture', () {
    _test('the window is secure on the key and the codes, and only then', (
      tester,
    ) async {
      await _open(tester);
      expect(_secure.on, isFalse);
      await _tap(tester, 'two-step-turn-on');
      expect(_secure.on, isFalse, reason: 'the password step shows no secret');
      await _type(tester, 'two-step-password', 'pw');
      await _tap(tester, 'two-step-password-submit');
      expect(_secure.on, isTrue);
      await _type(tester, 'two-step-code', '123456');
      await _tap(tester, 'two-step-confirm');
      expect(_secure.on, isTrue);
      await _tap(tester, 'two-step-saved');
      await _tap(tester, 'two-step-done');
      expect(_secure.on, isFalse);
    });

    _test('leaving the page drops the flag', (tester) async {
      await _open(tester);
      await _toKeyStep(tester);
      expect(_secure.on, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(_secure.on, isFalse);
    });
  });

  group('new backup codes', () {
    Future<void> toForm(WidgetTester tester) async {
      _server
        ..enabled = true
        ..remaining = 2;
      await _open(tester);
      await _tap(tester, 'two-step-regenerate');
    }

    _test('ask for the password and a code, then show ten new ones', (
      tester,
    ) async {
      await toForm(tester);
      await _type(tester, 'two-step-stepup-password', 'hunter2');
      await _type(tester, 'two-step-stepup-code', '123456');
      await _tap(tester, 'two-step-stepup-submit');
      final call = _server.to('/api/v1/me/mfa/backup-codes').single;
      expect(call.body, {'password': 'hunter2', 'code': '123456'});
      expect(find.text(_backup.first), findsOneWidget);
      expect(_text('two-step-backup-codes'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(_text('two-step-done')).onPressed,
        isNull,
      );
    });

    _test('accept a backup code in the code field', (tester) async {
      await toForm(tester);
      await _type(tester, 'two-step-stepup-password', 'pw');
      await _type(tester, 'two-step-stepup-code', 'ab12-cd34-ef56');
      await _tap(tester, 'two-step-stepup-submit');
      expect(
        _server.to('/api/v1/me/mfa/backup-codes').single.body['code'],
        'ab12-cd34-ef56',
      );
    });

    _test('refuse an empty password or code before any request', (
      tester,
    ) async {
      await toForm(tester);
      await _tap(tester, 'two-step-stepup-submit');
      expect(find.text('Enter your password.'), findsOneWidget);
      await _type(tester, 'two-step-stepup-password', 'pw');
      await _tap(tester, 'two-step-stepup-submit');
      expect(
        find.textContaining('code from your authenticator app'),
        findsOneWidget,
      );
      expect(_server.to('/api/v1/me/mfa/backup-codes'), isEmpty);
    });

    _test('a wrong code is shown and the old codes stay as they were', (
      tester,
    ) async {
      await toForm(tester);
      _server.next(
        '/api/v1/me/mfa/backup-codes',
        () => _err(401, 'invalid_code', 'That code is not right.'),
      );
      await _type(tester, 'two-step-stepup-password', 'pw');
      await _type(tester, 'two-step-stepup-code', '000000');
      await _tap(tester, 'two-step-stepup-submit');
      expect(find.text('That code is not right.'), findsOneWidget);
      expect(_text('two-step-backup-codes'), findsNothing);
      expect(
        tester
            .widget<TextField>(_text('two-step-stepup-password'))
            .controller!
            .text,
        'pw',
      );
    });

    _test('locked shows the wait', (tester) async {
      await toForm(tester);
      _server.next(
        '/api/v1/me/mfa/backup-codes',
        () => _err(429, 'mfa_locked', 'x', headers: {'retry-after': '1800'}),
      );
      await _type(tester, 'two-step-stepup-password', 'pw');
      await _type(tester, 'two-step-stepup-code', '000000');
      await _tap(tester, 'two-step-stepup-submit');
      expect(
        find.text('Too many wrong codes. Try again in 30 minutes.'),
        findsOneWidget,
      );
    });

    _test('Cancel returns to the status', (tester) async {
      await toForm(tester);
      await _tap(tester, 'two-step-stepup-cancel');
      expect(_text('two-step-regenerate'), findsOneWidget);
      expect(_server.to('/api/v1/me/mfa/backup-codes'), isEmpty);
    });
  });

  group('turning it off', () {
    Future<void> toForm(WidgetTester tester) async {
      _server.enabled = true;
      await _open(tester);
      await _tap(tester, 'two-step-turn-off');
    }

    _test('warns about other devices, then needs password and code', (
      tester,
    ) async {
      await toForm(tester);
      expect(find.textContaining('signs you out'), findsOneWidget);
      await _type(tester, 'two-step-stepup-password', 'hunter2');
      await _type(tester, 'two-step-stepup-code', '123 456');
      await _tap(tester, 'two-step-stepup-submit');
      final call = _server.to('/api/v1/me/mfa/disable').single;
      expect(call.body, {'password': 'hunter2', 'code': '123 456'});
      expect(_shown(tester, 'two-step-status'), contains('off'));
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('Two-step verification is off'),
        ),
        findsOneWidget,
      );
    });

    _test('a wrong password changes nothing', (tester) async {
      await toForm(tester);
      _server.next(
        '/api/v1/me/mfa/disable',
        () => _err(401, 'invalid_credentials', 'The password is not correct.'),
      );
      await _type(tester, 'two-step-stepup-password', 'nope');
      await _type(tester, 'two-step-stepup-code', '123456');
      await _tap(tester, 'two-step-stepup-submit');
      expect(find.text('The password is not correct.'), findsOneWidget);
      expect(_text('two-step-stepup-submit'), findsOneWidget);
      expect(_server.enabled, isTrue);
    });

    _test('required by the server\'s policy shows its message', (tester) async {
      await toForm(tester);
      _server.next(
        '/api/v1/me/mfa/disable',
        () => _err(
          403,
          'mfa_required_by_policy',
          'Your administrator requires two-step verification.',
        ),
      );
      await _type(tester, 'two-step-stepup-password', 'pw');
      await _type(tester, 'two-step-stepup-code', '123456');
      await _tap(tester, 'two-step-stepup-submit');
      expect(
        find.text('Your administrator requires two-step verification.'),
        findsOneWidget,
      );
    });

    _test('already off shows the status', (tester) async {
      await toForm(tester);
      _server.next('/api/v1/me/mfa/disable', () {
        _server.enabled = false;
        return _err(
          409,
          'mfa_not_enabled',
          'Two-step verification is not on for this account.',
        );
      });
      await _type(tester, 'two-step-stepup-password', 'pw');
      await _type(tester, 'two-step-stepup-code', '123456');
      await _tap(tester, 'two-step-stepup-submit');
      expect(_shown(tester, 'two-step-status'), contains('off'));
    });

    _test('offline keeps the form for a retry', (tester) async {
      await toForm(tester);
      _server.nextThrow(
        '/api/v1/me/mfa/disable',
        http.ClientException('refused'),
      );
      await _type(tester, 'two-step-stepup-password', 'pw');
      await _type(tester, 'two-step-stepup-code', '123456');
      await _tap(tester, 'two-step-stepup-submit');
      expect(find.text('Could not reach the server'), findsOneWidget);
      await _tap(tester, 'two-step-stepup-submit');
      expect(_shown(tester, 'two-step-status'), contains('off'));
    });

    _test('a key that cannot be opened on the server says to ask its admin', (
      tester,
    ) async {
      await toForm(tester);
      _server.next(
        '/api/v1/me/mfa/disable',
        () => _err(
          503,
          'mfa_unavailable',
          'Two-step verification is not available on this server right now. Ask its administrator to check the server log.',
        ),
      );
      await _type(tester, 'two-step-stepup-password', 'pw');
      await _type(tester, 'two-step-stepup-code', '123456');
      await _tap(tester, 'two-step-stepup-submit');
      expect(find.textContaining('Ask its administrator'), findsOneWidget);
    });
  });
}
