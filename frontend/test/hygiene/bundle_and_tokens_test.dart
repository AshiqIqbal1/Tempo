import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Source-level checks for the cover-led redesign acceptance criteria:
/// bundled fonts with licences, no runtime font fetching, and no hard-coded
/// colours, type sizes, spacing or radii in the restyled screens.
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
      final pubspec = File('pubspec.yaml').readAsStringSync();
      for (final family in families.keys) {
        expect(pubspec, contains('family: $family'));
      }
      final assets = RegExp(
        r'asset:\s*(\S+)',
      ).allMatches(pubspec).map((m) => m.group(1)!).toList();
      expect(assets, isNotEmpty);
      for (final a in assets) {
        expect(File(a).existsSync(), isTrue, reason: 'missing asset $a');
      }
    });
  });

  group('no runtime font fetching', () {
    test('google_fonts is not a dependency', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, isNot(contains('google_fonts')));
    });

    test(
      'no source file imports google_fonts or names a Google Fonts host',
      () {
        final offenders = <String>[];
        for (final f in _dartFiles('lib')) {
          final text = f.readAsStringSync();
          if (text.contains('google_fonts') ||
              text.contains('fonts.gstatic.com') ||
              text.contains('fonts.googleapis.com') ||
              text.contains('GoogleFonts')) {
            offenders.add(f.path);
          }
        }
        expect(offenders, isEmpty);
      },
    );
  });

  group('screens read tokens, not literals', () {
    // Screens and shared widgets. The theme module is where literals live.
    final files = [
      File('lib/main.dart'),
      ..._dartFiles('lib/src/views'),
      ..._dartFiles('lib/src/widgets'),
    ];

    final rules = <String, RegExp>{
      'hex colour literal': RegExp(r'0x[0-9A-Fa-f]{8}'),
      'Color(...) literal': RegExp(r'\bColor\(\s*0x'),
      'named Colors.*': RegExp(r'\bColors\.(?!transparent\b)\w+'),
      'font size literal': RegExp(r'fontSize:\s*[\d.]+'),
      'radius literal': RegExp(
        r'(?:Border)?Radius\.(?:circular|elliptical)\(\s*[\d.]+',
      ),
      'edge insets literal': RegExp(
        r'EdgeInsets(?:Directional)?\.(?:all|symmetric|only|fromLTRB|fromSTEB)\([^)]*\d',
      ),
      'sized dimension literal': RegExp(
        r'\b(?:width|height|size|minHeight|maxHeight|minWidth|maxWidth|'
        r'toolbarHeight|expandedHeight|collapsedHeight|elevation|blurRadius|'
        r'spreadRadius|strokeWidth|thickness|indent|iconSize|radius|'
        r'cacheWidth|cacheHeight|memCacheWidth|memCacheHeight):\s*[1-9]',
      ),
      'SizedBox literal': RegExp(r'\bSizedBox\(\s*[1-9]'),
      'alpha literal': RegExp(r'\b(?:alpha|opacity):\s*[\d.]+'),
      'withOpacity': RegExp(r'\.withOpacity\('),
    };

    test('the scanner sees the screens it is meant to guard', () {
      final names = files.map((f) => f.uri.pathSegments.last).toSet();
      expect(
        names,
        containsAll([
          'main.dart',
          'library.dart',
          'artist_detail.dart',
          'search.dart',
          'playlists.dart',
          'playlist_detail.dart',
          'settings.dart',
          'full_player.dart',
          'mini_player.dart',
          'queue_view.dart',
          'equalizer.dart',
          'add_to_playlist.dart',
        ]),
      );
    });

    for (final entry in rules.entries) {
      test('no ${entry.key} in screens or shared widgets', () {
        final hits = <String>[];
        for (final f in files) {
          final lines = f.readAsLinesSync();
          // Match on the whole text so multi-line argument lists are seen,
          // then report the line of the match start.
          final text = lines.join('\n');
          for (final m in entry.value.allMatches(text)) {
            final line = text.substring(0, m.start).split('\n').length;
            final src = lines[line - 1].trim();
            if (src.startsWith('//') || src.startsWith('///')) continue;
            hits.add('${f.path}:$line: ${m.group(0)!.replaceAll('\n', ' ')}');
          }
        }
        expect(hits, isEmpty, reason: hits.take(400).join('\n'));
      });
    }
  });
}

Iterable<File> _dartFiles(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'));
