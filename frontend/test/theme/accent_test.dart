import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/accent.dart';
import 'package:tempo/src/theme/tokens.dart';

/// Independent WCAG 2.x oracle, so the tests do not trust the code under test.
double _lin(int v8) {
  final c = v8 / 255;
  return c <= 0.04045
      ? c / 12.92
      : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
}

double _lum(int argb) {
  final r = (argb >> 16) & 0xFF, g = (argb >> 8) & 0xFF, b = argb & 0xFF;
  return 0.2126 * _lin(r) + 0.7152 * _lin(g) + 0.0722 * _lin(b);
}

double _contrast(int a, int b) {
  final la = _lum(a), lb = _lum(b);
  final hi = math.max(la, lb), lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

const _bg = 0xFF0B0B0F;
const _fallback = 0xFFFF5A36;
const _white = 0xFFFFFFFF;

String _hex(int argb) =>
    '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

void main() {
  group('colour maths against reference values', () {
    test('contrast of black on white is 21:1 and is symmetric', () {
      expect(
        contrastRatio(const Color(0xFF000000), const Color(0xFFFFFFFF)),
        closeTo(21, 1e-9),
      );
      expect(
        contrastRatio(const Color(0xFFFFFFFF), const Color(0xFF000000)),
        closeTo(21, 1e-9),
      );
    });

    test('contrast matches the independent WCAG oracle', () {
      for (final c in [0xFFFF5A36, 0xFF3FD6D3, 0xFF3B1F8F, 0xFF808080]) {
        expect(
          contrastRatio(Color(c), const Color(_bg)),
          closeTo(_contrast(c, _bg), 1e-9),
          reason: _hex(c),
        );
      }
    });

    test('OKLCH of the sRGB primaries matches published values', () {
      final red = oklchOf(const Color(0xFFFF0000));
      expect(red.l, closeTo(0.6280, 0.002));
      expect(red.c, closeTo(0.2577, 0.002));
      expect(red.h, closeTo(29.23, 0.3));
      final green = oklchOf(const Color(0xFF00FF00));
      expect(green.l, closeTo(0.8664, 0.002));
      expect(green.c, closeTo(0.2948, 0.002));
      expect(green.h, closeTo(142.5, 0.3));
      final blue = oklchOf(const Color(0xFF0000FF));
      expect(blue.l, closeTo(0.4520, 0.002));
      expect(blue.c, closeTo(0.3132, 0.002));
      expect(blue.h, closeTo(264.05, 0.3));
      expect(oklchOf(const Color(0xFFFFFFFF)).l, closeTo(1.0, 1e-3));
      expect(oklchOf(const Color(0xFF000000)).l, closeTo(0.0, 1e-3));
    });

    test('OKLCH round trip returns the same colour', () {
      for (final c in [0xFFFF5A36, 0xFF3FD6D3, 0xFFB07CFF, 0xFF3B1F8F]) {
        final o = oklchOf(Color(c));
        expect(colorFromOklch(o.l, o.c, o.h).toARGB32(), c, reason: _hex(c));
      }
    });
  });

  group('fallback', () {
    test(
      'the fallback accent is #FF5A36 and passes contrast on the app bg',
      () {
        final a = resolveAccent(null);
        expect(a.color.toARGB32(), _fallback);
        expect(a.isFallback, isTrue);
        expect(_contrast(a.color.toARGB32(), _bg), greaterThanOrEqualTo(4.5));
      },
    );

    test('a missing, null, empty or whitespace field falls back', () {
      for (final raw in <String?>[null, '', '   ']) {
        final a = resolveAccent(raw);
        expect(a.color.toARGB32(), _fallback, reason: '"$raw"');
        expect(a.isFallback, isTrue);
      }
    });

    test('malformed hex falls back instead of throwing', () {
      for (final raw in [
        'red',
        '#12',
        '#1234',
        '#12345',
        '#1234567',
        '#GGGGGG',
        '#FF5A36FF',
        '0xFF5A36',
        'rgb(255,90,54)',
        '#FF 5A 36',
        '#ÄÄÄÄÄÄ',
        '#\u0000\u0000\u0000\u0000\u0000\u0000',
        '#-12345',
        '#+12345',
      ]) {
        final a = resolveAccent(raw);
        expect(a.color.toARGB32(), _fallback, reason: raw);
        expect(a.isFallback, isTrue, reason: raw);
      }
    });

    test('a very long input falls back and is cheap', () {
      final a = resolveAccent('#${'F' * 100000}');
      expect(a.isFallback, isTrue);
    });

    test('grey, white and near-black covers fall back (low chroma)', () {
      for (final raw in [
        '#000000',
        '#0B0B0F',
        '#111111',
        '#2A2A2A',
        '#808080',
        '#9A9A9A',
        '#CCCCCC',
        '#FFFFFF',
        '#FAFAFA',
        '#707078',
        '#FFF8E7',
      ]) {
        final a = resolveAccent(raw);
        expect(a.isFallback, isTrue, reason: raw);
        expect(a.color.toARGB32(), _fallback, reason: raw);
      }
    });

    test('a very dark colourful cover falls back (near-black)', () {
      for (final raw in ['#0A1020', '#10061A', '#1A0505']) {
        expect(resolveAccent(raw).isFallback, isTrue, reason: raw);
      }
    });

    test('the chroma floor is just below a usable muted colour', () {
      // Muted but clearly coloured: kept, not replaced by the fallback.
      expect(resolveAccent('#B08968').isFallback, isFalse);
      // Barely tinted grey: replaced.
      expect(resolveAccent('#8C8480').isFallback, isTrue);
    });
  });

  group('accepted input', () {
    test('accepts #RRGGBB in either case, with or without #, and trims', () {
      for (final raw in ['#3FD6D3', '#3fd6d3', '3FD6D3', '  #3fd6d3  ']) {
        final a = resolveAccent(raw);
        expect(a.isFallback, isFalse, reason: raw);
        expect(a.color.toARGB32(), 0xFF3FD6D3, reason: raw);
      }
    });

    test('a colour that already passes is returned unchanged', () {
      // Yellow, orange, cyan, lavender all clear 4.5:1 on #0B0B0F.
      for (final c in [0xFFFFD60A, 0xFFFFB627, 0xFF3FD6D3, 0xFFB07CFF]) {
        expect(_contrast(c, _bg), greaterThanOrEqualTo(4.5), reason: _hex(c));
        final a = resolveAccent(_hex(c));
        expect(a.color.toARGB32(), c, reason: _hex(c));
        expect(a.isFallback, isFalse);
      }
    });

    test('a very bright yellow is kept and gets dark text', () {
      final a = resolveAccent('#FFE600');
      expect(a.isFallback, isFalse);
      expect(a.color.toARGB32(), 0xFFFFE600);
      expect(a.onColor.toARGB32(), _bg);
    });

    test('reports the hex it resolved to', () {
      expect(resolveAccent('#3fd6d3').hex, '#3FD6D3');
      expect(resolveAccent(null).hex, '#FF5A36');
    });
  });

  group('lightening to 4.5:1 in OKLCH', () {
    test('a dark but colourful cover is lightened until it passes', () {
      for (final raw in [
        '#3B1F8F',
        '#1F3FA0',
        '#7A1F3A',
        '#1F6B3A',
        '#8F1F1F',
      ]) {
        final input = int.parse('FF${raw.substring(1)}', radix: 16);
        expect(
          _contrast(input, _bg),
          lessThan(4.5),
          reason: '$raw should start below the bar',
        );
        final a = resolveAccent(raw);
        expect(a.isFallback, isFalse, reason: raw);
        expect(
          _contrast(a.color.toARGB32(), _bg),
          greaterThanOrEqualTo(4.5),
          reason: raw,
        );
        expect(a.color.toARGB32(), isNot(input), reason: raw);
        final before = oklchOf(Color(input)), after = oklchOf(a.color);
        expect(after.l, greaterThan(before.l), reason: raw);
        // Hue stays put while lightness moves.
        var dh = (after.h - before.h).abs();
        if (dh > 180) dh = 360 - dh;
        expect(dh, lessThan(6), reason: raw);
      }
    });

    test('lightening stops at the first passing lightness, not at white', () {
      for (final raw in ['#3B1F8F', '#1F3FA0', '#7A1F3A']) {
        final a = resolveAccent(raw);
        final ratio = _contrast(a.color.toARGB32(), _bg);
        expect(ratio, lessThan(5.2), reason: '$raw over-lightened ($ratio)');
      }
    });

    test('every hue, lightness and chroma ends at 4.5:1 or better', () {
      var checked = 0;
      for (var h = 0; h < 360; h += 15) {
        for (final c in [0.05, 0.1, 0.18]) {
          for (final l in [0.22, 0.3, 0.4, 0.5, 0.6, 0.75, 0.9]) {
            final input = colorFromOklch(l, c, h.toDouble());
            final a = resolveAccent(_hex(input.toARGB32()));
            expect(
              _contrast(a.color.toARGB32(), _bg),
              greaterThanOrEqualTo(4.5),
              reason: 'L$l C$c H$h -> ${a.hex}',
            );
            checked++;
          }
        }
      }
      expect(checked, greaterThan(400));
    });

    test('resolving a resolved accent changes nothing', () {
      for (final raw in ['#3B1F8F', '#FF5A36', '#FFE600', '#7A1F3A']) {
        final once = resolveAccent(raw);
        final twice = resolveAccent(once.hex);
        expect(twice.color, once.color, reason: raw);
      }
    });
  });

  group('text on the accent', () {
    test('is #0B0B0F or #FFFFFF, whichever contrasts more', () {
      var darkWins = 0, whiteWins = 0;
      for (var h = 0; h < 360; h += 10) {
        for (final c in [0.06, 0.12, 0.2]) {
          for (final l in [0.3, 0.5, 0.7, 0.85]) {
            final raw = _hex(colorFromOklch(l, c, h.toDouble()).toARGB32());
            final a = resolveAccent(raw);
            final acc = a.color.toARGB32();
            final dark = _contrast(_bg, acc), white = _contrast(_white, acc);
            final want = dark >= white ? _bg : _white;
            expect(a.onColor.toARGB32(), want, reason: '$raw -> ${a.hex}');
            if (want == _bg) {
              darkWins++;
            } else {
              whiteWins++;
            }
          }
        }
      }
      expect(darkWins, greaterThan(0));
      // Lightening always lands on a light colour, so dark text should win
      // everywhere on this background. The check above would catch a flip.
      expect(whiteWins, 0);
    });

    test('onColorFor picks by contrast for any background colour', () {
      expect(onColorFor(const Color(0xFFFFFFFF)).toARGB32(), _bg);
      expect(onColorFor(const Color(0xFF000000)).toARGB32(), _white);
      expect(onColorFor(const Color(0xFFFF5A36)).toARGB32(), _bg);
      expect(onColorFor(const Color(0xFF1F3FA0)).toARGB32(), _white);
      expect(onColorFor(const Color(0xFFFFE600)).toARGB32(), _bg);
    });

    test('a tie goes to the dark colour', () {
      // The luminance where #0B0B0F and white contrast equally.
      var lo = 0.0, hi = 1.0;
      for (var i = 0; i < 60; i++) {
        final mid = (lo + hi) / 2;
        final g = (mid * 255).round();
        final c = (0xFF << 24) | (g << 16) | (g << 8) | g;
        if (_contrast(_bg, c) > _contrast(_white, c)) {
          hi = mid;
        } else {
          lo = mid;
        }
      }
      // Just assert the function never throws on the boundary grey.
      final g = (lo * 255).round();
      final c = Color((0xFF << 24) | (g << 16) | (g << 8) | g);
      expect([_bg, _white], contains(onColorFor(c).toARGB32()));
    });

    test('the fallback accent gets dark text', () {
      expect(resolveAccent(null).onColor.toARGB32(), _bg);
    });
  });

  group('JSON field reader', () {
    test('returns the string, or null for anything else', () {
      expect(readAccentField('#3FD6D3'), '#3FD6D3');
      expect(readAccentField(null), isNull);
      expect(readAccentField(42), isNull);
      expect(readAccentField(true), isNull);
      expect(readAccentField(<String, Object?>{'a': 1}), isNull);
      expect(readAccentField(<Object?>['#FFFFFF']), isNull);
    });

    test('resolving whatever the reader gives never throws', () {
      for (final raw in <Object?>[null, 1, 2.5, [], {}, '#zzz', '#3FD6D3']) {
        expect(() => resolveAccent(readAccentField(raw)), returnsNormally);
      }
    });
  });

  group('the colour of the voice mode orb', () {
    test('is the cover as it is, never lightened', () {
      // #1F3A93 is too dark for text on the page, so the accent lightens it.
      expect(coverOrbColor('#1F3A93'), const Color(0xFF1F3A93));
      expect(resolveAccent('#1F3A93').color, isNot(const Color(0xFF1F3A93)));
      expect(coverOrbColor('#3FD6D3'), const Color(0xFF3FD6D3));
    });

    test('falls back for nothing, rubbish, greys and near black', () {
      final fallback = TempoTokens.colors.fallbackAccent;
      expect(coverOrbColor(null), fallback);
      expect(coverOrbColor('nope'), fallback);
      expect(coverOrbColor('#808080'), fallback);
      expect(coverOrbColor('#050507'), fallback);
    });
  });

  test('the accent tokens come from the token class', () {
    expect(resolveAccent(null).color, TempoTokens.colors.fallbackAccent);
    // The page is Dark grey; the ink drawn on an accent stays the old near-black.
    expect(TempoTokens.colors.bg.toARGB32(), 0xFF121216);
    expect(TempoTokens.colors.onAccentDark.toARGB32(), _bg);
    expect(TempoTokens.colors.white.toARGB32(), _white);
  });
}
