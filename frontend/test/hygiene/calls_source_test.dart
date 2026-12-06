import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What the calls folder holds are people's names and numbers. It must be
/// plain computation: nothing in it can write them down, print them or send
/// them anywhere, so a later change that tries to has to change this test on
/// purpose (spec P1, P2 and P9).
void main() {
  final files = Directory('lib/src/calls')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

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

  test('no printing or logging', () {
    final bad = RegExp(
      r'\bprint\s*\(|debugPrint|developer\.log|dart:developer|\blog\s*\(|stdout|stderr|Logger',
    );
    for (final f in files) {
      expect(bad.hasMatch(source(f)), isFalse, reason: f.path);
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
    for (final f in files) {
      expect(RegExp(r'\bthrow\b').hasMatch(source(f)), isFalse, reason: f.path);
    }
  });

  test('imports only the Dart core libraries and the folder itself', () {
    final imp = RegExp(r'''import\s+['"]([^'"]+)['"]''');
    for (final f in files) {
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
