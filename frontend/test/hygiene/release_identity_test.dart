import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/main.dart' show tempoAudioServiceConfig;
import 'package:yaml/yaml.dart';

/// The 3.0 release identity: the app installs as its own Android app next to
/// the old com.example.frontend build, and the Dart package is named tempo.
///
/// `flutter test` runs with the package root (`frontend/`) as the working
/// directory.
const _appId = 'io.github.ashiqiqbal1.tempo';
const _oldAppId = 'com.example.frontend';
const _oldPackage = 'frontend';

void main() {
  final pubspec = loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
  final gradle = File('android/app/build.gradle.kts').readAsStringSync();

  group('Dart package', () {
    test('is named tempo, with a real description', () {
      expect(pubspec['name'], 'tempo');
      expect(pubspec['description'], isNot(contains('A new Flutter project')));
    });

    test('is version 3.0.0', () {
      expect(pubspec['version'], startsWith('3.0.0+'));
    });

    test('no source file still imports package:frontend', () {
      final stale = [
        for (final dir in ['lib', 'test'])
          for (final f in Directory(dir).listSync(recursive: true))
            if (f is File &&
                f.path.endsWith('.dart') &&
                !f.path.endsWith('release_identity_test.dart') &&
                f.readAsStringSync().contains('package:$_oldPackage/'))
              f.path,
      ];
      expect(stale, isEmpty);
    });
  });

  group('Android identity', () {
    test('namespace and applicationId are the new id', () {
      expect(gradle, contains('namespace = "$_appId"'));
      expect(gradle, contains('applicationId = "$_appId"'));
    });

    test('the old com.example.frontend id appears nowhere in the build', () {
      expect(gradle, isNot(contains(_oldAppId)));
      for (final f in Directory('android').listSync(recursive: true)) {
        if (f is! File) continue;
        if (!RegExp(r'\.(kt|kts|xml|gradle|properties)$').hasMatch(f.path)) {
          continue;
        }
        expect(
          f.readAsStringSync(),
          isNot(contains(_oldAppId)),
          reason: f.path,
        );
      }
    });

    test('MainActivity lives in the new package', () {
      const dir = 'android/app/src/main/kotlin/io/github/ashiqiqbal1/tempo';
      final activity = File('$dir/MainActivity.kt');
      expect(activity.existsSync(), isTrue);
      expect(activity.readAsStringSync(), contains('package $_appId'));
      expect(
        Directory('android/app/src/main/kotlin/com').existsSync(),
        isFalse,
        reason: 'the old source folder is gone',
      );
    });

    test('release signing still comes from key.properties', () {
      expect(gradle, contains('key.properties'));
      expect(gradle, contains('TEMPO_ALLOW_DEBUG_SIGNING'));
    });
  });

  test('the notification channel id uses the new id', () {
    expect(
      tempoAudioServiceConfig.androidNotificationChannelId,
      '$_appId.channel.audio',
    );
  });
}
