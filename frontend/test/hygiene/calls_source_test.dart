import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What the calls folder holds are people's names and numbers. Nothing in it
/// can write them down, print them or send them anywhere, so a later change
/// that tries to has to change this test on purpose (spec P1, P2 and P9).
///
/// Two levels. The privacy rules (no printing or logging, no network, files,
/// storage or server code) hold for every file in the folder, the native
/// bridge included. The strict pure Dart rules (no throwing, only the Dart
/// core libraries) hold for the phrase reader, the matcher, the number
/// cleaner and any file added to the folder later. The three bridge files are
/// the only ones left out of the strict rules: they talk to the phone through
/// the Flutter platform channel and the permission plugin, and report a
/// failure by throwing a fixed error that holds no name or number. The bridge
/// has its own source guard in android_manifest_test.dart.
void main() {
  final files = Directory('lib/src/calls')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  const bridgeFiles = {
    'contacts_port.dart',
    'dialer_port.dart',
    'device_calls.dart',
  };

  String name(File f) => f.uri.pathSegments.last;

  // Every file that is not named above, so a new file is strict by default.
  final pureFiles = files.where((f) => !bridgeFiles.contains(name(f))).toList();

  String source(File f) {
    // Without comments, so that a note that says "never print" is allowed.
    return f
        .readAsLinesSync()
        .map((l) {
          final i = l.indexOf('//');
          return i < 0 ? l : l.substring(0, i);
        })
        .join('\n');
  }

  test('the folder exists and has code in it', () {
    expect(files, isNotEmpty);
  });

  test(
    'the strict rules cover the pure files and leave out only the bridge',
    () {
      final strict = pureFiles.map(name).toSet();
      expect(
        strict,
        containsAll(<String>{
          'call_phrase.dart',
          'contact_match.dart',
          'phone_number.dart',
          'number_choice.dart',
          'name_score.dart',
          'fold.dart',
          'sound.dart',
          'contact.dart',
          'calls.dart',
          'call_answer.dart',
          'call_prompt.dart',
          'call_runner.dart',
          'region_code.dart',
          'call_voice.dart',
        }),
      );
      expect(strict.intersection(bridgeFiles), isEmpty);
    },
  );

  test('no printing or logging', () {
    final bad = RegExp(
      r'\bprint\s*\(|debugPrint|developer\.log|dart:developer|\blog\s*\(|stdout|stderr|Logger',
    );
    for (final f in files) {
      expect(bad.hasMatch(source(f)), isFalse, reason: f.path);
    }
  });

  test('the chat side of a call does not log either', () {
    // The chat controller holds the question about a call, with a name and a
    // number in it, and the providers hand it the phone's contacts.
    final bad = RegExp(
      r'\bprint\s*\(|debugPrint|developer\.log|dart:developer|\blog\s*\(|stdout|stderr|Logger',
    );
    for (final path in [
      'lib/src/assistant/chat_controller.dart',
      'lib/src/assistant/chat_state.dart',
      'lib/src/assistant/call_providers.dart',
      'lib/src/assistant/voice_controller.dart',
    ]) {
      expect(bad.hasMatch(source(File(path))), isFalse, reason: path);
    }
  });

  test('no network, files, storage or server code', () {
    final bad = RegExp(
      r'''import\s+['"](?:dart:io|dart:html|dart:ffi|package:http|package:shared_preferences|package:flutter_secure_storage|package:connectivity_plus|package:tempo/src/(?:api|assistant|auth|data|services)/)''',
    );
    for (final f in files) {
      final m = bad.firstMatch(source(f));
      expect(m, isNull, reason: '${f.path}: ${m?.group(0)}');
    }
  });

  test('no throwing, so no error message can hold a name or a number', () {
    for (final f in pureFiles) {
      expect(RegExp(r'\bthrow\b').hasMatch(source(f)), isFalse, reason: f.path);
    }
  });

  test('imports only the Dart core libraries and the folder itself', () {
    final imp = RegExp(r'''import\s+['"]([^'"]+)['"]''');
    for (final f in pureFiles) {
      for (final m in imp.allMatches(source(f))) {
        final uri = m.group(1)!;
        final fine =
            uri.startsWith('dart:core') ||
            uri.startsWith('dart:math') ||
            uri.startsWith('dart:collection') ||
            uri.startsWith('package:tempo/src/calls/') ||
            !uri.contains(':');
        expect(fine, isTrue, reason: '${f.path} imports $uri');
      }
    }
  });
}
