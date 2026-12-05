import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/main.dart' show tempoAudioServiceConfig;
import 'package:xml/xml.dart';

/// The Android launcher icon contract: option 11 (cover gradient mark raised
/// 3.5 dp on a black tile) ships as real, alpha-carrying resources at every
/// density, with a themed layer and a pure white notification icon.
///
/// `flutter test` runs with the package root (`frontend/`) as the working
/// directory.
const _res = 'android/app/src/main/res';
const _androidNs = 'http://schemas.android.com/apk/res/android';

const _densities = {
  'mdpi': 1.0,
  'hdpi': 1.5,
  'xhdpi': 2.0,
  'xxhdpi': 3.0,
  'xxxhdpi': 4.0,
};

class _Px {
  _Px(this.w, this.h, this.rgba);
  final int w;
  final int h;
  final List<int> rgba;

  int a(int x, int y) => rgba[(y * w + x) * 4 + 3];
  int r(int x, int y) => rgba[(y * w + x) * 4];
  int g(int x, int y) => rgba[(y * w + x) * 4 + 1];
  int b(int x, int y) => rgba[(y * w + x) * 4 + 2];
}

/// Minimal exact PNG reader (8-bit RGBA, non-interlaced). The engine decoder
/// premultiplies alpha and would blur the "pure white" check.
Future<_Px> _decode(String path) async {
  final file = File(path);
  expect(file.existsSync(), isTrue, reason: 'missing $path');
  final bytes = file.readAsBytesSync();
  final bd = ByteData.sublistView(bytes);
  var pos = 8;
  var w = 0, h = 0;
  final idat = <int>[];
  while (pos < bytes.length) {
    final len = bd.getUint32(pos);
    final type = String.fromCharCodes(bytes.sublist(pos + 4, pos + 8));
    final body = bytes.sublist(pos + 8, pos + 8 + len);
    if (type == 'IHDR') {
      w = ByteData.sublistView(body).getUint32(0);
      h = ByteData.sublistView(body).getUint32(4);
      expect(body[8], 8, reason: '$path bit depth');
      expect(body[9], 6, reason: '$path must be RGBA');
      expect(body[12], 0, reason: '$path must not be interlaced');
    } else if (type == 'IDAT') {
      idat.addAll(body);
    }
    pos += 12 + len;
  }
  final raw = zlib.decode(idat);
  final stride = w * 4;
  final out = List<int>.filled(h * stride, 0);
  for (var y = 0; y < h; y++) {
    final filter = raw[y * (stride + 1)];
    for (var i = 0; i < stride; i++) {
      final x = raw[y * (stride + 1) + 1 + i];
      final left = i >= 4 ? out[y * stride + i - 4] : 0;
      final up = y > 0 ? out[(y - 1) * stride + i] : 0;
      final upLeft = (y > 0 && i >= 4) ? out[(y - 1) * stride + i - 4] : 0;
      final v = switch (filter) {
        0 => x,
        1 => x + left,
        2 => x + up,
        3 => x + ((left + up) >> 1),
        _ => x + _paeth(left, up, upLeft),
      };
      out[y * stride + i] = v & 0xFF;
    }
  }
  return _Px(w, h, out);
}

int _paeth(int a, int b, int c) {
  final p = a + b - c;
  final pa = (p - a).abs(), pb = (p - b).abs(), pc = (p - c).abs();
  if (pa <= pb && pa <= pc) return a;
  return pb <= pc ? b : c;
}

/// Farthest opaque pixel from the canvas centre, in dp.
double _reach(_Px p, double density, {int threshold = 8}) {
  var far = 0.0;
  final c = p.w / 2;
  for (var y = 0; y < p.h; y++) {
    for (var x = 0; x < p.w; x++) {
      if (p.a(x, y) > threshold) {
        final dx = x + 0.5 - c;
        final dy = y + 0.5 - c;
        final d = dx * dx + dy * dy;
        if (d > far) far = d;
      }
    }
  }
  return sqrt(far) / density;
}

void main() {
  group('adaptive foreground', () {
    for (final e in _densities.entries) {
      test(
        '${e.key}: 108 dp canvas, real transparency, mark inside the safe zone',
        () async {
          final p = await _decode(
            '$_res/drawable-${e.key}/ic_launcher_foreground.png',
          );
          final size = (108 * e.value).round();
          expect([p.w, p.h], [size, size]);
          // Corners are transparent (today's icon is an opaque square).
          for (final (x, y) in [
            (0, 0),
            (size - 1, 0),
            (0, size - 1),
            (size - 1, size - 1),
          ]) {
            expect(p.a(x, y), 0);
          }
          var opaque = 0;
          var clear = 0;
          for (var y = 0; y < p.h; y++) {
            for (var x = 0; x < p.w; x++) {
              final a = p.a(x, y);
              if (a > 240) opaque++;
              if (a == 0) clear++;
            }
          }
          expect(
            opaque,
            greaterThan(size * size ~/ 50),
            reason: 'artwork present',
          );
          expect(
            clear,
            greaterThan(size * size ~/ 2),
            reason: 'mostly transparent',
          );
          // Safe zone: 66 dp circle (radius 33) survives round, squircle and square masks.
          expect(_reach(p, e.value), lessThanOrEqualTo(33.0));
        },
      );
    }

    test(
      'is painted in the cover gradient (amber to rose), not white',
      () async {
        final p = await _decode(
          '$_res/drawable-xxxhdpi/ic_launcher_foreground.png',
        );
        var r = 0, g = 0, b = 0, n = 0;
        for (var y = 0; y < p.h; y++) {
          for (var x = 0; x < p.w; x++) {
            if (p.a(x, y) > 250) {
              r += p.r(x, y);
              g += p.g(x, y);
              b += p.b(x, y);
              n++;
            }
          }
        }
        expect(r / n, greaterThan(200));
        expect(g / n, lessThan(160));
        expect(b / n, lessThan(160));
      },
    );

    test('is raised: the artwork sits above the canvas centre', () async {
      final p = await _decode(
        '$_res/drawable-xxxhdpi/ic_launcher_foreground.png',
      );
      var minY = p.h, maxY = 0;
      for (var y = 0; y < p.h; y++) {
        for (var x = 0; x < p.w; x++) {
          if (p.a(x, y) > 8) {
            if (y < minY) minY = y;
            if (y > maxY) maxY = y;
          }
        }
      }
      final centre = (minY + maxY) / 2;
      // The raised mark's box centre is above the canvas centre (216) by about 3.5 dp.
      expect(centre, lessThan(p.h / 2 - 2 * 4));
    });
  });

  group('adaptive background and manifest layers', () {
    final root = XmlDocument.parse(
      File('$_res/mipmap-anydpi-v26/ic_launcher.xml').readAsStringSync(),
    ).rootElement;
    String? layer(String name) =>
        root.getElement(name)?.getAttribute('drawable', namespace: _androidNs);

    test(
      'declares background, foreground and monochrome with no extra inset',
      () {
        expect(root.name.local, 'adaptive-icon');
        expect(layer('background'), '@color/ic_launcher_background');
        expect(layer('foreground'), '@drawable/ic_launcher_foreground');
        expect(layer('monochrome'), '@drawable/ic_launcher_monochrome');
        for (final name in ['background', 'foreground', 'monochrome']) {
          expect(
            root.getElement(name)!.childElements,
            isEmpty,
            reason: '$name is not wrapped in an inset',
          );
        }
      },
    );

    test('background is the black tile in light and dark', () {
      Map<String, String> colors(String path) => {
        for (final c in XmlDocument.parse(
          File(path).readAsStringSync(),
        ).rootElement.findElements('color'))
          c.getAttribute('name')!: c.innerText.trim(),
      };
      expect(
        colors('$_res/values/colors.xml')['ic_launcher_background'],
        '#000000',
      );
      final night = File('$_res/values-night/colors.xml');
      if (night.existsSync()) {
        expect(colors(night.path), isNot(contains('ic_launcher_background')));
      }
    });
  });

  group('themed monochrome layer', () {
    for (final e in _densities.entries) {
      test(
        '${e.key}: same silhouette as the foreground, single colour, in the safe zone',
        () async {
          final fg = await _decode(
            '$_res/drawable-${e.key}/ic_launcher_foreground.png',
          );
          final mono = await _decode(
            '$_res/drawable-${e.key}/ic_launcher_monochrome.png',
          );
          expect([mono.w, mono.h], [fg.w, fg.h]);
          var diff = 0;
          var opaque = 0;
          for (var y = 0; y < fg.h; y++) {
            for (var x = 0; x < fg.w; x++) {
              if ((fg.a(x, y) - mono.a(x, y)).abs() > 16) diff++;
              if (mono.a(x, y) > 240) {
                opaque++;
                expect(
                  [mono.r(x, y), mono.g(x, y), mono.b(x, y)],
                  [255, 255, 255],
                );
              }
            }
          }
          expect(opaque, greaterThan(0));
          expect(diff, lessThan(fg.w * fg.h ~/ 500));
          expect(_reach(mono, e.value), lessThanOrEqualTo(33.0));
        },
      );
    }
  });

  group('notification small icon', () {
    const sizes = {
      'mdpi': 24,
      'hdpi': 36,
      'xhdpi': 48,
      'xxhdpi': 72,
      'xxxhdpi': 96,
    };
    for (final e in sizes.entries) {
      test('${e.key}: ${e.value} px, pure white on transparent', () async {
        final p = await _decode('$_res/drawable-${e.key}/ic_stat_tempo.png');
        expect([p.w, p.h], [e.value, e.value]);
        var opaque = 0;
        var clear = 0;
        for (var y = 0; y < p.h; y++) {
          for (var x = 0; x < p.w; x++) {
            final a = p.a(x, y);
            if (a == 0) clear++;
            if (a > 0) {
              opaque++;
              expect(
                [p.r(x, y), p.g(x, y), p.b(x, y)],
                [255, 255, 255],
                reason: 'pixel $x,$y',
              );
            }
          }
        }
        expect(opaque, greaterThan(p.w * p.h ~/ 10));
        expect(clear, greaterThan(0));
      });
    }

    test('the configured notification icon exists at every density', () {
      final icon = tempoAudioServiceConfig.androidNotificationIcon;
      expect(icon, startsWith('drawable/'));
      final name = icon.substring('drawable/'.length);
      for (final d in sizes.keys) {
        expect(
          File('$_res/drawable-$d/$name.png').existsSync(),
          isTrue,
          reason: '$icon missing in $d',
        );
      }
    });
  });

  group('notification icon survives release shrinking', () {
    // The icon is looked up by its string name at runtime, so the resource
    // shrinker cannot see a reference and drops it from release builds. A
    // keep rule is the only thing that holds it.
    test('res/raw/keep.xml keeps the configured notification icon', () {
      final icon = tempoAudioServiceConfig.androidNotificationIcon;
      final file = File('$_res/raw/keep.xml');
      expect(file.existsSync(), isTrue, reason: 'no keep rule for $icon');
      final keep = XmlDocument.parse(file.readAsStringSync()).rootElement
          .getAttribute('keep', namespace: 'http://schemas.android.com/tools');
      expect(keep, isNotNull);
      final kept = keep!.split(',').map((e) => e.trim());
      expect(kept, contains('@$icon'));
    });
  });

  group('legacy launcher icon', () {
    const sizes = {
      'mdpi': 48,
      'hdpi': 72,
      'xhdpi': 96,
      'xxhdpi': 144,
      'xxxhdpi': 192,
    };
    for (final e in sizes.entries) {
      test(
        '${e.key}: ${e.value} px with an alpha channel, black tile, gradient mark',
        () async {
          final p = await _decode('$_res/mipmap-${e.key}/ic_launcher.png');
          expect([p.w, p.h], [e.value, e.value]);
          expect(p.a(0, 0), 0, reason: 'rounded tile corner is transparent');
          expect(p.a(p.w ~/ 2, p.h - p.h ~/ 6), 255);
          // Tile area outside the mark is black.
          expect(
            [
              p.r(p.w ~/ 2, p.h - p.h ~/ 8),
              p.g(p.w ~/ 2, p.h - p.h ~/ 8),
              p.b(p.w ~/ 2, p.h - p.h ~/ 8),
            ],
            [0, 0, 0],
          );
        },
      );
    }
  });
}
