import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

/// What the Android manifest must say for login and the connect link.
///
/// `flutter test` runs with the package root (`frontend/`) as the working
/// directory.
const _androidNs = 'http://schemas.android.com/apk/res/android';

void main() {
  final manifest = XmlDocument.parse(
    File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
  );

  String? attr(XmlElement e, String name) =>
      e.getAttribute(name, namespace: _androidNs);

  XmlElement activity() => manifest
      .findAllElements('activity')
      .firstWhere((a) => attr(a, 'name') == '.MainActivity');

  group('the connect link', () {
    test('tempo://connect opens the app from a camera or a browser', () {
      final filters = activity().findElements('intent-filter').where((f) {
        return f
            .findElements('data')
            .any(
              (d) =>
                  attr(d, 'scheme') == 'tempo' && attr(d, 'host') == 'connect',
            );
      }).toList();
      expect(filters, hasLength(1), reason: 'one tempo://connect filter');
      final filter = filters.single;
      expect(
        filter.findElements('action').map((a) => attr(a, 'name')),
        contains('android.intent.action.VIEW'),
      );
      expect(
        filter.findElements('category').map((c) => attr(c, 'name')),
        containsAll([
          'android.intent.category.DEFAULT',
          'android.intent.category.BROWSABLE',
        ]),
      );
    });

    test('only tempo://connect is claimed, not every tempo:// address', () {
      for (final d in activity().findAllElements('data')) {
        if (attr(d, 'scheme') == 'tempo') {
          expect(attr(d, 'host'), 'connect');
        }
      }
    });

    test('the Flutter engine does not also route the link itself', () {
      // app_links delivers the link; the engine would try to open it as a
      // route and fail.
      final flag = manifest
          .findAllElements('meta-data')
          .where((m) => attr(m, 'name') == 'flutter_deeplinking_enabled');
      expect(flag, hasLength(1));
      expect(attr(flag.single, 'value'), 'false');
    });

    test('the launcher entry is unchanged', () {
      final main = activity().findElements('intent-filter').where((f) {
        return f
            .findElements('action')
            .any((a) => attr(a, 'name') == 'android.intent.action.MAIN');
      });
      expect(main, hasLength(1));
      expect(
        activity().getAttribute('exported', namespace: _androidNs),
        'true',
      );
    });
  });

  group('the session token store', () {
    test(
      'Auto Backup is off, so a restored phone never gets an unreadable token',
      () {
        final app = manifest.findAllElements('application').single;
        expect(attr(app, 'allowBackup'), 'false');
      },
    );
  });

  group('voice for the assistant', () {
    Iterable<String?> permissions() =>
        manifest.findAllElements('uses-permission').map((p) => attr(p, 'name'));

    test('the microphone permission is asked for, and no other new one', () {
      expect(permissions(), contains('android.permission.RECORD_AUDIO'));
      expect(
        permissions(),
        isNot(contains('android.permission.BLUETOOTH_CONNECT')),
        reason: 'the headset is not needed to listen',
      );
    });

    test('the recognizer and the voice engine can be seen on Android 11', () {
      final queries = manifest.findAllElements('queries').single;
      final actions = queries
          .findAllElements('action')
          .map((a) => attr(a, 'name'))
          .toSet();
      expect(actions, contains('android.speech.RecognitionService'));
      expect(actions, contains('android.intent.action.TTS_SERVICE'));
    });

    test('the text selection query is still there', () {
      final actions = manifest
          .findAllElements('queries')
          .single
          .findAllElements('action')
          .map((a) => attr(a, 'name'));
      expect(actions, contains('android.intent.action.PROCESS_TEXT'));
    });

    test('the microphone is not claimed as a required feature', () {
      // A phone without one can still play music.
      final features = manifest
          .findAllElements('uses-feature')
          .where((f) => attr(f, 'name') == 'android.hardware.microphone');
      for (final f in features) {
        expect(attr(f, 'required'), 'false');
      }
    });
  });
}
