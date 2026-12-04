import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// The bundled-font contract: each family ships real TrueType data and its
/// OFL licence, pubspec.yaml declares them, and google_fonts (which fetches
/// fonts at runtime) is not a dependency.
///
/// `flutter test` runs with the package root (`frontend/`) as the working
/// directory.
void main() {
  group('fonts are bundled', () {
    const families = {
      'Space Grotesk': 'assets/fonts/SpaceGrotesk',
      'Inter': 'assets/fonts/Inter',
    };

    test('each family ships a font file and its OFL licence', () {
      for (final dir in families.values) {
        final files = Directory(dir).listSync().whereType<File>().toList();
        final names = files.map((f) => f.uri.pathSegments.last).toList();
        expect(
          names.any((n) => n.endsWith('.ttf')),
          isTrue,
          reason: 'no .ttf in $dir',
        );
        expect(names, contains('OFL.txt'), reason: 'no licence in $dir');
        final ofl = File('$dir/OFL.txt').readAsStringSync();
        expect(ofl, contains('SIL OPEN FONT LICENSE'));
      }
    });

    test('font files are real TrueType data, not placeholders', () {
      for (final dir in families.values) {
        for (final f in Directory(
          dir,
        ).listSync().whereType<File>().where((f) => f.path.endsWith('.ttf'))) {
          final bytes = f.readAsBytesSync();
          expect(bytes.length, greaterThan(50 * 1024), reason: f.path);
          // sfnt version 0x00010000 (TrueType outlines).
          expect(bytes.sublist(0, 4), [0x00, 0x01, 0x00, 0x00], reason: f.path);
        }
      }
    });

    test('pubspec declares both families and every declared asset exists', () {
      final fonts = (_pubspec()['flutter'] as YamlMap)['fonts'] as YamlList;
      final declared = {
        for (final entry in fonts.cast<YamlMap>())
          entry['family'] as String: [
            for (final f in (entry['fonts'] as YamlList).cast<YamlMap>())
              f['asset'] as String,
          ],
      };
      expect(declared.keys, containsAll(families.keys));
      for (final family in families.keys) {
        final assets = declared[family]!;
        expect(assets, isNotEmpty, reason: 'no asset for $family');
        for (final a in assets) {
          expect(a, startsWith('${families[family]}/'));
          expect(File(a).existsSync(), isTrue, reason: 'missing asset $a');
        }
      }
    });
  });

  test('google_fonts is not a dependency', () {
    final pubspec = _pubspec();
    for (final section in ['dependencies', 'dev_dependencies']) {
      final deps = pubspec[section] as YamlMap? ?? YamlMap();
      expect(deps.containsKey('google_fonts'), isFalse, reason: section);
    }
  });
}

YamlMap _pubspec() =>
    loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
