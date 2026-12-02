import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Static checks on the Android build configuration and repository hygiene.
// Signing behaviour itself is covered by tool/test_release_signing.sh because
// it needs a real Gradle build.
void main() {
  final manifest =
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

  group('AndroidManifest', () {
    test('declares WAKE_LOCK for screen-off playback', () {
      expect(manifest, contains('android.permission.WAKE_LOCK'));
    });

    test('declares the audio_service MediaButtonReceiver for headset buttons',
        () {
      expect(
        manifest,
        contains(
            'android:name="com.ryanheise.audioservice.MediaButtonReceiver"'),
      );
      expect(manifest, contains('android.intent.action.MEDIA_BUTTON'));
    });

    test('exports the receiver', () {
      final receiver = RegExp(
        r'<receiver[^>]*MediaButtonReceiver[^>]*>',
        dotAll: true,
      ).firstMatch(manifest);
      expect(receiver, isNotNull);
      expect(receiver!.group(0), contains('android:exported="true"'));
    });
  });

  group('Gradle', () {
    test('JVM heap is a sensible fixed size (1G to 4G) for local and CI', () {
      final props = File('android/gradle.properties').readAsStringSync();
      final xmx = RegExp(r'-Xmx(\d+)([GgMm])').firstMatch(props);
      expect(xmx, isNotNull, reason: 'org.gradle.jvmargs must set -Xmx');
      final n = int.parse(xmx!.group(1)!);
      final mb = xmx.group(2)!.toLowerCase() == 'g' ? n * 1024 : n;
      expect(mb, inInclusiveRange(1024, 4096));
    });

    test('release signing never silently falls back to the debug key', () {
      final gradle = File('android/app/build.gradle.kts').readAsStringSync();
      expect(gradle, contains('key.properties'));
      expect(gradle, contains('TEMPO_ALLOW_DEBUG_SIGNING'));
      expect(
        RegExp(r'signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)')
            .hasMatch(gradle),
        isFalse,
        reason: 'release must not be hard-wired to the debug signing config',
      );
    });

    test('key.properties and keystores are gitignored', () {
      final ignore = File('android/.gitignore').readAsStringSync();
      expect(ignore, contains('key.properties'));
      expect(ignore, contains('*.jks'));
      expect(ignore, contains('*.keystore'));
    });
  });

  group('Repository', () {
    test('pubspec.lock exists and is not ignored', () {
      expect(File('pubspec.lock').existsSync(), isTrue);
      final rootIgnore = File('../.gitignore').readAsStringSync();
      expect(
        rootIgnore.split('\n').map((l) => l.trim()),
        isNot(contains('*.lock')),
        reason: 'a blanket *.lock rule hides pubspec.lock',
      );
    });

    test('stray duplicate images and the text-file thumb.jpg are removed', () {
      for (final f in ['art.jpg', 'test.jpg', 'thumb.jpg']) {
        expect(File(f).existsSync(), isFalse, reason: '$f should be removed');
      }
    });

    test('the logo asset used by pubspec and README is kept', () {
      expect(File('assets/icon.png').existsSync(), isTrue);
    });

    test('README documents release keystore and key.properties', () {
      final readme = File('../README.md').readAsStringSync();
      expect(readme, contains('keytool'));
      expect(readme, contains('key.properties'));
      expect(readme, contains('TEMPO_ALLOW_DEBUG_SIGNING'));
    });
  });
}
