import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:tempo/src/theme/tokens.dart';

/// Minimum contrast of an accent on the app background (WCAG AA for text).
const double kMinAccentContrast = 4.5;

/// A cover whose OKLCH chroma is below this is "grey" for our purposes
/// (greys, black, white and barely tinted covers): its accent would look
/// muddy, so the fallback is used instead. Muted but clearly coloured
/// covers sit above it.
const double kMinAccentChroma = 0.04;

/// A cover darker than this OKLCH lightness is "near black". Lightening it
/// all the way to 4.5:1 would turn it into an unrelated pastel.
const double kMinAccentLightness = 0.20;

/// An accent resolved for drawing on the app background.
class TempoAccent {
  const TempoAccent({
    required this.color,
    required this.onColor,
    required this.isFallback,
  });

  /// The colour to use for fills, icons and text on the app background.
  /// Its contrast on [TempoColors.bg] is at least [kMinAccentContrast].
  final Color color;

  /// Text or icon colour to draw on top of [color]: the dark background
  /// colour or white, whichever contrasts more.
  final Color onColor;

  /// True when the cover gave no usable colour and the fallback was used.
  final bool isFallback;

  String get hex => _hex(color);
  String get onHex => _hex(onColor);

  /// The accent [t] of the way from [a] to [b], for the glide between two
  /// songs. The colour blends; the text colour steps at the halfway point,
  /// because a blend of dark and white is a grey that reads on nothing.
  static TempoAccent lerp(TempoAccent a, TempoAccent b, double t) {
    if (t <= 0) return a;
    if (t >= 1) return b;
    final near = t < 0.5 ? a : b;
    return TempoAccent(
      color: Color.lerp(a.color, b.color, t)!,
      onColor: near.onColor,
      isFallback: near.isFallback,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TempoAccent &&
      other.color == color &&
      other.onColor == onColor &&
      other.isFallback == isFallback;

  @override
  int get hashCode => Object.hash(color, onColor, isFallback);

  @override
  String toString() =>
      'TempoAccent($hex on $onHex'
      '${isFallback ? ', fallback' : ''})';
}

/// Reads the optional `accent` field of an album or track JSON object.
///
/// The server may not send it yet, or may send null or a wrong type; any of
/// those give null, which [resolveAccent] turns into the fallback.
String? readAccentField(Object? raw) => raw is String ? raw : null;

/// [resolveAccent] for a colour that is not a `#RRGGBB` string yet, such as
/// the wallpaper colour. Same contrast and fallback rules.
TempoAccent resolveAccentColor(Color? color) =>
    resolveAccent(color == null ? null : _hex(color));

/// Resolves the accent to use for a cover.
///
/// [hex] is the `#RRGGBB` the server computed from the cover, or null. A
/// missing, malformed, grey or near-black value gives the fallback
/// (`#FF5A36`). Otherwise the colour is kept if it already has at least
/// 4.5:1 contrast on `#0B0B0F`, and lightened in OKLCH (hue and chroma held,
/// chroma reduced only to stay inside sRGB) until it does.
TempoAccent resolveAccent(String? hex) {
  const colors = TempoTokens.colors;
  final parsed = parseHexColor(hex);
  if (parsed == null) return _fallbackAccent;

  final lch = oklchOf(parsed);
  if (lch.l < kMinAccentLightness || lch.c < kMinAccentChroma) {
    return _fallbackAccent;
  }

  if (contrastRatio(parsed, colors.bg) >= kMinAccentContrast) {
    return TempoAccent(
      color: parsed,
      onColor: onColorFor(parsed),
      isFallback: false,
    );
  }

  for (var i = 1; i <= 400; i++) {
    final l = lch.l + i * 0.0025;
    if (l >= 1) break;
    final candidate = colorFromOklch(l, lch.c, lch.h);
    if (contrastRatio(candidate, colors.bg) >= kMinAccentContrast) {
      return TempoAccent(
        color: candidate,
        onColor: onColorFor(candidate),
        isFallback: false,
      );
    }
  }
  // Unreachable for finite input (white has 18:1), kept as a safe landing.
  return TempoAccent(
    color: colors.white,
    onColor: colors.onAccentDark,
    isFallback: false,
  );
}

/// The colour of a cover as it is, for the voice mode orb.
///
/// The board draws the orb in the cover's own colour, so unlike
/// [resolveAccent] this does not lighten it for contrast: the orb is a
/// picture, not text. A missing, malformed, grey or near-black value still
/// gives the fallback (`#FF5A36`), so a plain cover does not give a muddy orb.
Color coverOrbColor(String? hex) {
  final parsed = parseHexColor(hex);
  if (parsed == null) return TempoTokens.colors.fallbackAccent;
  final lch = oklchOf(parsed);
  if (lch.l < kMinAccentLightness || lch.c < kMinAccentChroma) {
    return TempoTokens.colors.fallbackAccent;
  }
  return parsed;
}

TempoAccent get _fallbackAccent {
  const colors = TempoTokens.colors;
  return TempoAccent(
    color: colors.fallbackAccent,
    onColor: onColorFor(colors.fallbackAccent),
    isFallback: true,
  );
}

/// The text colour for drawing on [background]: `#0B0B0F` or `#FFFFFF`,
/// whichever contrasts more (the dark one on a tie).
Color onColorFor(Color background) {
  const colors = TempoTokens.colors;
  final dark = contrastRatio(colors.onAccentDark, background);
  final light = contrastRatio(colors.white, background);
  return dark >= light ? colors.onAccentDark : colors.white;
}

/// Parses a strict `#RRGGBB` (the `#` is optional, case and surrounding
/// whitespace are ignored). Anything else, including 3 or 8 digit forms,
/// returns null.
Color? parseHexColor(String? input) {
  if (input == null) return null;
  var s = input.trim();
  if (s.startsWith('#')) s = s.substring(1);
  if (s.length != 6 || !_hex6.hasMatch(s)) return null;
  return Color(0xFF000000 | int.parse(s, radix: 16));
}

final RegExp _hex6 = RegExp(r'^[0-9A-Fa-f]{6}$');

String _hex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

// ---------------------------------------------------------------------------
// WCAG contrast

/// WCAG 2.x relative luminance of an opaque sRGB colour.
double relativeLuminance(Color color) {
  final v = color.toARGB32();
  final r = _linear((v >> 16) & 0xFF);
  final g = _linear((v >> 8) & 0xFF);
  final b = _linear(v & 0xFF);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

/// WCAG 2.x contrast ratio, from 1 to 21.
double contrastRatio(Color a, Color b) {
  final la = relativeLuminance(a), lb = relativeLuminance(b);
  final hi = math.max(la, lb), lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

double _linear(int v8) {
  final c = v8 / 255;
  return c <= 0.04045
      ? c / 12.92
      : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
}

double _gamma(double lin) {
  final c = lin <= 0.0031308
      ? lin * 12.92
      : 1.055 * math.pow(lin, 1 / 2.4) - 0.055;
  return c;
}

// ---------------------------------------------------------------------------
// OKLCH (Björn Ottosson's OKLab, https://bottosson.github.io/posts/oklab/)

/// A colour in OKLCH: lightness 0..1, chroma (about 0..0.33), hue in degrees.
class Oklch {
  const Oklch(this.l, this.c, this.h);
  final double l;
  final double c;
  final double h;

  @override
  String toString() =>
      'Oklch(${l.toStringAsFixed(3)}, ${c.toStringAsFixed(3)}, '
      '${h.toStringAsFixed(1)})';
}

/// Converts an opaque sRGB colour to OKLCH.
Oklch oklchOf(Color color) {
  final v = color.toARGB32();
  final r = _linear((v >> 16) & 0xFF);
  final g = _linear((v >> 8) & 0xFF);
  final b = _linear(v & 0xFF);

  final l = _cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
  final m = _cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
  final s = _cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);

  final bigL = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s;
  final a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s;
  final bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s;

  final chroma = math.sqrt(a * a + bb * bb);
  var hue = math.atan2(bb, a) * 180 / math.pi;
  if (hue < 0) hue += 360;
  return Oklch(bigL, chroma, chroma < 1e-9 ? 0 : hue);
}

/// Converts OKLCH to an opaque sRGB colour. A colour outside the sRGB gamut
/// keeps its lightness and hue and loses chroma until it fits.
Color colorFromOklch(double l, double c, double h) {
  var chroma = c;
  var rgb = _toLinearRgb(l, chroma, h);
  if (!_inGamut(rgb)) {
    var lo = 0.0, hi = chroma;
    for (var i = 0; i < 24; i++) {
      final mid = (lo + hi) / 2;
      if (_inGamut(_toLinearRgb(l, mid, h))) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    chroma = lo;
    rgb = _toLinearRgb(l, chroma, h);
  }
  int to8(double lin) =>
      (_gamma(lin.clamp(0.0, 1.0)) * 255).round().clamp(0, 255);
  return Color(
    0xFF000000 | (to8(rgb[0]) << 16) | (to8(rgb[1]) << 8) | to8(rgb[2]),
  );
}

List<double> _toLinearRgb(double bigL, double chroma, double hueDeg) {
  final hr = hueDeg * math.pi / 180;
  final a = chroma * math.cos(hr);
  final b = chroma * math.sin(hr);

  final l = math.pow(bigL + 0.3963377774 * a + 0.2158037573 * b, 3).toDouble();
  final m = math.pow(bigL - 0.1055613458 * a - 0.0638541728 * b, 3).toDouble();
  final s = math.pow(bigL - 0.0894841775 * a - 1.2914855480 * b, 3).toDouble();

  return [
    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
  ];
}

bool _inGamut(List<double> rgb) =>
    rgb.every((v) => v >= -0.0005 && v <= 1.0005);

double _cbrt(double x) =>
    x < 0 ? -math.pow(-x, 1 / 3).toDouble() : math.pow(x, 1 / 3).toDouble();
