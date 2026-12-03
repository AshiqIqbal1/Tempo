import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Repository hygiene, answered by git itself. Release signing is covered end
// to end by tool/test_release_signing.sh because it needs a real Gradle build.
ProcessResult git(List<String> args) => Process.runSync('git', args);

bool tracked(String path) =>
    git(['ls-files', '--error-unmatch', '--', path]).exitCode == 0;

void main() {
  test('release signing secrets are gitignored', () {
    for (final path in [
      'android/key.properties',
      'android/upload.jks',
      'android/app/release.keystore',
    ]) {
      final result = git(['check-ignore', '-q', '--', path]);
      expect(result.exitCode, 0, reason: '$path must be ignored by git');
    }
  });

  test('pubspec.lock is tracked', () {
    expect(tracked('pubspec.lock'), isTrue);
  });

  test(
    'stray duplicate images and the text-file thumb.jpg are not tracked',
    () {
      for (final path in ['art.jpg', 'test.jpg', 'thumb.jpg']) {
        expect(tracked(path), isFalse, reason: '$path should be removed');
      }
    },
  );

  test('the launcher icon source assets/icon.png is tracked', () {
    expect(tracked('assets/icon.png'), isTrue);
  });
}
