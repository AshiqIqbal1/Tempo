import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

// The colours, the ring and the shaders of the small assistant orb. Every
// number comes from the voice mode board's orb (`.orbv` and its parts in
// phone.css, `wavePath` in board.js). Nothing here knows about widgets, so it
// can be tested and reused by any size of the orb.

// ---------------------------------------------------------------------------
// Colours

Color _rgb(double r, double g, double b, [double a = 1]) => Color.from(
  alpha: a,
  red: r.clamp(0.0, 1.0),
  green: g.clamp(0.0, 1.0),
  blue: b.clamp(0.0, 1.0),
);

/// [a] mixed with [b], [t] being the share of [b] (CSS `color-mix` in sRGB).
Color orbMix(Color a, Color b, double t) =>
    _rgb(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t);

double _toLinear(double c) =>
    c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

double _fromLinear(double c) => c <= 0.0031308
    ? c * 12.92
    : 1.055 * math.pow(c, 1 / 2.4).toDouble() - 0.055;

/// [a] mixed with [b] in Oklab, [t] being the share of [b]. It keeps the
/// brightness of a mix of two bright colours, which a plain sRGB mix loses.
Color orbMixOklab(Color a, Color b, double t) {
  List<double> lab(Color c) {
    final r = _toLinear(c.r), g = _toLinear(c.g), bl = _toLinear(c.b);
    final l = math.pow(
      0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * bl,
      1 / 3,
    );
    final m = math.pow(
      0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * bl,
      1 / 3,
    );
    final s = math.pow(
      0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * bl,
      1 / 3,
    );
    return [
      0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
      1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
      0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
    ];
  }

  final x = lab(a), y = lab(b);
  final ll = x[0] + (y[0] - x[0]) * t;
  final aa = x[1] + (y[1] - x[1]) * t;
  final bb = x[2] + (y[2] - x[2]) * t;
  final l = math.pow(ll + 0.3963377774 * aa + 0.2158037573 * bb, 3);
  final m = math.pow(ll - 0.1055613458 * aa - 0.0638541728 * bb, 3);
  final s = math.pow(ll - 0.0894841775 * aa - 1.2914855480 * bb, 3);
  return _rgb(
    _fromLinear(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
    _fromLinear(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
    _fromLinear(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s),
    1,
  );
}

/// The colour with CSS `grayscale(1) brightness(.55)` applied: the
/// Assistant-off look of the core.
Color orbGrey(Color c) {
  final v = (0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b) * 0.55;
  return _rgb(v, v, v, c.a);
}

/// The palette of one orb, all worked out from its accent `--o1`.
class OrbColors {
  const OrbColors._({
    required this.o1,
    required this.o2,
    required this.o3,
    required this.o4,
    required this.warm,
    required this.coreHigh,
    required this.coreLow,
  });

  factory OrbColors.of(Color accent) {
    final o1 = _rgb(accent.r, accent.g, accent.b);
    return OrbColors._(
      o1: o1,
      // o2: 38% accent, the rest white.
      o2: orbMix(o1, const Color(0xFFFFFFFF), 0.62),
      // o3: half accent, half the deep violet.
      o3: orbMix(o1, const Color(0xFF14082A), 0.5),
      // o4: 55% accent, the rest blue, in Oklab.
      o4: orbMixOklab(o1, const Color(0xFF5B8CFF), 0.45),
      // The sixth blob: 42% accent, the rest amber, in Oklab.
      warm: orbMixOklab(o1, const Color(0xFFFFB04A), 0.58),
      coreHigh: orbMix(o1, const Color(0xFFFFFFFF), 0.1),
      coreLow: orbMix(o1, const Color(0xFF000000), 0.52),
    );
  }

  final Color o1, o2, o3, o4, warm, coreHigh, coreLow;
}

// ---------------------------------------------------------------------------
// The ring

const _wvn = [2, 3, 5, 7, 11, 13];
const _wvw = [1.0, 0.8, 0.5, 0.3, 0.18, 0.1];

/// The board's `wavePath`: 112 points on a wobbly circle of radius [base],
/// in a 200 x 200 box centred on zero. [amp] is how far it wobbles, [hf] how
/// much the fast wobbles count, [dir] flips the way the wave runs.
List<Offset> orbWavePoints({
  required double phase,
  required double base,
  required double amp,
  required double seed,
  double hf = 1,
  double dir = 1,
}) {
  const n = 112;
  final w = [for (var i = 0; i < 6; i++) _wvw[i] * (i > 2 ? hf : 1)];
  final ws = w.fold<double>(0, (a, b) => a + b);
  return [
    for (var j = 0; j < n; j++)
      () {
        final th = j / n * 6.2832;
        var v = 0.0;
        for (var i = 0; i < 6; i++) {
          v +=
              w[i] *
              math.sin(
                _wvn[i] * th +
                    seed * (i + 1.3) +
                    phase * (0.55 + 0.3 * i) * (i.isOdd ? -1 : 1) * dir,
              );
        }
        final r = base + amp * 2.1 * v / ws;
        return Offset(r * math.cos(th), r * math.sin(th));
      }(),
  ];
}

/// How a mood wobbles its ring: the board's `WAMP` (amount, and the weight of
/// the fast wobbles).
class OrbWave {
  const OrbWave(this.amp, this.hf);

  final double amp;
  final double hf;

  static const idle = OrbWave(0.2, 1);
  static const listening = OrbWave(0.6, 0.9);
  static const thinking = OrbWave(0.5, 0.3);
  static const speaking = OrbWave(1.1, 0.9);
}

/// The two ring paths of a mood, in the board's 200 x 200 units. They never
/// change for a mood (the board only turns them), so they are built once and
/// shared by every orb.
class OrbRings {
  const OrbRings._(this.outer, this.inner);

  final Path outer;
  final Path inner;

  static final _cache = <OrbWave, OrbRings>{};

  // A fixed seed, so every orb has the same stable shape. (The board gives each
  // orb on the page its own.)
  static const _seed = 3.8;
  static const _phase = 11.78;

  static OrbRings of(OrbWave wave) => _cache[wave] ??= _build(wave);

  static OrbRings _build(OrbWave wave) {
    // The chat sizes use the board's `small` option: the wave counts 2.6x.
    final amp = wave.amp * 2.6;
    Path close(List<Offset> pts) {
      final p = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (final o in pts.skip(1)) {
        p.lineTo(o.dx, o.dy);
      }
      return p..close();
    }

    return OrbRings._(
      close(
        orbWavePoints(
          phase: _phase,
          base: 76,
          amp: amp,
          seed: _seed,
          hf: wave.hf,
        ),
      ),
      close(
        orbWavePoints(
          phase: _phase + 2,
          base: 85,
          amp: amp * 0.5,
          seed: _seed + 3.3,
          hf: wave.hf,
          dir: -1,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// The blobs

/// Which colour of the palette a blob is filled with.
enum OrbTint { o2, o3, o4, warm, white }

/// One of the six blurred shapes in the core. Sizes and places are fractions
/// of the core's box, the way `.b1` to `.b6` give them in percent.
class OrbBlob {
  const OrbBlob({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.opacity,
    required this.blur,
    required this.tint,
    required this.slide,
    required this.grow,
    this.turn = 0,
    this.turnTo = 0,
    this.minor = false,
  });

  final double left, top, width, height;
  final double opacity;
  final OrbTint tint;

  /// The blur, as a share of the orb's size (`--sz * .058`).
  final double blur;

  /// Where it drifts to at the half of its keyframes, as a share of its own
  /// width and height.
  final Offset slide;

  /// Its scale at the half of its keyframes.
  final double grow;

  /// Its tilt in degrees at rest and at the half of its keyframes.
  final double turn, turnTo;

  /// Dropped from orbs too small for it to show.
  final bool minor;

  double get cx => left + width / 2 - 0.5;
  double get cy => top + height / 2 - 0.5;
}

/// In the board's paint order: b1, b2, b3, b6, b4, b5.
const orbBlobs = [
  OrbBlob(
    left: -0.12,
    top: -0.10,
    width: 0.78,
    height: 0.60,
    opacity: 0.95,
    blur: 0.058,
    tint: OrbTint.o2,
    slide: Offset(0.24, 0.16),
    grow: 1.14,
  ),
  OrbBlob(
    left: 0.14,
    top: 0.46,
    width: 0.90,
    height: 0.66,
    opacity: 0.9,
    blur: 0.058,
    tint: OrbTint.o3,
    slide: Offset(-0.24, -0.18),
    grow: 1.1,
  ),
  OrbBlob(
    left: 0.46,
    top: -0.08,
    width: 0.62,
    height: 0.62,
    opacity: 0.85,
    blur: 0.058,
    tint: OrbTint.o4,
    slide: Offset(-0.22, 0.24),
    grow: 0.9,
  ),
  OrbBlob(
    left: 0.38,
    top: 0.48,
    width: 0.54,
    height: 0.54,
    opacity: 0.7,
    blur: 0.058,
    tint: OrbTint.warm,
    slide: Offset(-0.30, -0.18),
    grow: 1.15,
  ),
  OrbBlob(
    left: 0.02,
    top: 0.32,
    width: 0.74,
    height: 0.30,
    opacity: 0.62,
    blur: 0.05,
    tint: OrbTint.white,
    slide: Offset(0.16, 0.22),
    grow: 1,
    turn: -24,
    turnTo: -2,
  ),
  OrbBlob(
    left: 0.34,
    top: 0.60,
    width: 0.48,
    height: 0.16,
    opacity: 0.42,
    blur: 0.045,
    tint: OrbTint.white,
    slide: Offset(-0.26, -0.14),
    grow: 1,
    turn: 16,
    turnTo: 30,
    minor: true,
  ),
];

/// The share of the core's width the blobs reach before the blur has faded
/// them out; the shaders are made for a unit disc and stretched to each blob.
double _reach(OrbBlob b) => 1 + 2.5 * _sigmaRatio(b);

/// The blur as a share of the blob's own radius.
double _sigmaRatio(OrbBlob b) =>
    b.blur / math.sqrt(b.width / 2 * (b.height / 2));

/// The error function (Abramowitz and Stegun 7.1.26), good to about 1e-7.
double _erf(double z) {
  final x = z.abs();
  final t = 1 / (1 + 0.3275911 * x);
  final e =
      1 -
      (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t -
                      0.284496736) *
                  t +
              0.254829592) *
          t *
          math.exp(-x * x);
  return z < 0 ? -e : e;
}

/// The share of the normal curve below [z] standard deviations.
double _normal(double z) => 0.5 * (1 + _erf(z / math.sqrt2));

/// The share of a flat disc's colour that is left at [d] radii from its
/// middle once it is blurred by [sigma] radii.
double _edge(double d, double sigma) => _normal((1 - d) / sigma);

Shader _blobShader(OrbBlob b, Color color) {
  final sigma = _sigmaRatio(b);
  final reach = _reach(b);
  final stops = <double>[];
  final colors = <Color>[];
  const steps = 9;
  for (var i = 0; i <= steps; i++) {
    final t = i / steps;
    stops.add(t);
    final alpha = i == steps ? 0.0 : _edge(t * reach, sigma);
    colors.add(color.withValues(alpha: alpha * b.opacity));
  }
  return Gradient.radial(Offset.zero, 1, colors, stops);
}

/// How far out a blob's unit-disc shader reaches, for stretching it.
double orbBlobReach(OrbBlob b) => _reach(b);

// ---------------------------------------------------------------------------
// The look: every paint of one orb in one accent and mood

/// A turn of a quarter anticlockwise about the origin, as a column-major 4x4.
final _quarterBack = Float64List.fromList(const [
  0, -1, 0, 0, //
  1, 0, 0, 0,
  0, 0, 1, 0,
  0, 0, 0, 1,
]);

/// The paints of an orb, ready to draw. They are made in the orb's own units
/// (the box is 1 wide) so the same ones draw it at any size, and rebuilt only
/// when the accent, the mood or the voice level changes.
class OrbLook {
  OrbLook({
    required this.accent,
    required this.dim,
    required this.auroraOpacity,
    required this.ringOpacity,
    required this.haloOpacity,
    required this.lv,
    required this.px,
  }) {
    final c = OrbColors.of(accent);
    // The core wears the grey filter; the halo and the ring do not.
    Color core(Color x, [double alpha = 1]) {
      final v = dim ? orbGrey(x) : x;
      return v.withValues(alpha: alpha * x.a);
    }

    halo = Paint()
      ..shader = Gradient.radial(Offset.zero, haloReach, [
        c.o1.withValues(alpha: 0.6 * haloOpacity),
        c.o1.withValues(alpha: 0),
      ]);

    // The outer glow, `0 0 80px o1 42%`. Its size is in screen px on the board
    // and does not follow the orb's size, so on a small orb it is a very faint
    // haze that is not worth drawing.
    final sigma = 40 / px;
    final spread = math.sqrt(sigma * sigma + 0.125);
    final peak = 0.42 * 0.25 / (2 * sigma * sigma + 0.25);
    if (peak >= 0.04) {
      glowReach = 3 * spread;
      const steps = 8;
      final glow = core(c.o1);
      glowPaint = Paint()
        ..shader = Gradient.radial(
          Offset.zero,
          glowReach,
          [
            for (var i = 0; i <= steps; i++)
              glow.withValues(
                alpha: i == steps
                    ? 0
                    : peak * math.exp(-math.pow(i / steps * 3, 2) / 2),
              ),
          ],
          [for (var i = 0; i <= steps; i++) i / steps],
        );
    }

    coreFill = Paint()
      ..shader = Gradient.radial(Offset.zero, 1, [
        core(c.coreHigh),
        core(c.coreLow),
      ]);

    // The two inset shadows under the blobs: a dark one pushed up from the
    // bottom edge, a light one pushed down from the top.
    Paint inset(Color color, double dy, double blur, double alpha) {
      const reachR = 0.5;
      final stops = <double>[];
      final colors = <Color>[];
      final outer = reachR + 2.5 * blur;
      for (final z in [-2.5, -1.5, -0.75, 0.0, 0.75, 1.5, 2.5]) {
        final d = reachR + blur * z;
        stops.add(d / outer);
        colors.add(color.withValues(alpha: alpha * _normal(z)));
      }
      return Paint()
        ..shader = Gradient.radial(Offset(0, dy), outer, colors, stops);
    }

    insetDark = inset(core(const Color(0xFF000000)), -24 / 230, 23 / 230, 0.3);
    insetLight = inset(core(const Color(0xFFFFFFFF)), 14 / 230, 17 / 230, 0.22);

    blobPaints = [
      for (final b in orbBlobs)
        Paint()
          ..shader = _blobShader(
            b,
            core(switch (b.tint) {
              OrbTint.o2 => c.o2,
              OrbTint.o3 => c.o3,
              OrbTint.o4 => c.o4,
              OrbTint.warm => c.warm,
              OrbTint.white => const Color(0xFFFFFFFF),
            }),
          ),
    ];

    final o2 = core(c.o2);
    final o4 = core(c.o4);
    // The conic aurora: from the top, clockwise, as `conic-gradient(from 0deg,
    // ...)`. The stops that sit between two colours use the colour on each
    // side so nothing greys in the middle.
    aurora = Paint()
      ..blendMode = BlendMode.screen
      ..shader = Gradient.sweep(
        Offset.zero,
        [
          o2.withValues(alpha: 0),
          o2.withValues(alpha: 0.75 * auroraOpacity),
          o2.withValues(alpha: 0),
          o4.withValues(alpha: 0),
          o4.withValues(alpha: 0.7 * auroraOpacity),
          o4.withValues(alpha: 0),
          o4.withValues(alpha: 0),
        ],
        const [0, 0.14, 0.30, 0.30, 0.54, 0.76, 1],
        TileMode.clamp,
        0,
        2 * math.pi,
        // A sweep starts at 3 o'clock; turn it a quarter back so it starts at
        // the top. Its two ends are both clear, so the seam cannot be seen.
        _quarterBack,
      );

    glossTop = Paint()
      ..shader = Gradient.radial(
        Offset.zero,
        1,
        [
          core(const Color(0xFFFFFFFF), 0.55),
          core(const Color(0xFFFFFFFF), 0),
          core(const Color(0xFFFFFFFF), 0),
        ],
        const [0, 0.7, 1],
      );
    glossBottom = Paint()
      ..shader = Gradient.radial(
        const Offset(0, 0.6),
        1,
        [
          core(const Color(0xFF000000), 0.35),
          core(const Color(0xFF000000), 0),
          core(const Color(0xFF000000), 0),
        ],
        const [0, 0.6, 1],
      );

    // The ring is stroked in the board's units, with a gradient from the
    // blue-ish colour through the accent to the pale one.
    Shader ringShader(double alpha) => Gradient.linear(
      const Offset(-70, -70),
      const Offset(70, 70),
      [
        c.o4.withValues(alpha: alpha),
        c.o1.withValues(alpha: alpha),
        c.o2.withValues(alpha: alpha),
      ],
      const [0, 0.5, 1],
    );
    Paint stroke(Shader shader) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..shader = shader;
    final glowAlpha = (0.22 + lv * 0.55) * ringOpacity;
    ringLine = stroke(ringShader(ringOpacity));
    // The soft line under it is a 3 px stroke blurred by 1.2 px on the board;
    // two strokes of different width and weight stand in for the blur, which
    // would cost an offscreen pass for every orb on every frame.
    ringGlowWide = stroke(ringShader(glowAlpha * 0.4));
    ringGlowNarrow = stroke(ringShader(glowAlpha * 0.75));
    ringOuter = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..color = c.o2.withValues(alpha: 0.7 * 0.5 * ringOpacity);
  }

  final Color accent;
  final bool dim;
  final double auroraOpacity;
  final double ringOpacity;
  final double haloOpacity;
  final double lv;
  final double px;

  /// The halo reaches 74% of its own half width, which is 74% of the orb's.
  static const haloReach = 0.74 * 0.74;

  late final Paint halo;
  Paint? glowPaint;
  double glowReach = 0;
  late final Paint coreFill;
  late final Paint insetDark;
  late final Paint insetLight;
  late final List<Paint> blobPaints;
  late final Paint aurora;
  late final Paint glossTop;
  late final Paint glossBottom;
  late final Paint ringLine;
  late final Paint ringGlowWide;
  late final Paint ringGlowNarrow;
  late final Paint ringOuter;

  bool matches({
    required Color accent,
    required bool dim,
    required double auroraOpacity,
    required double ringOpacity,
    required double haloOpacity,
    required double lv,
    required double px,
  }) =>
      this.accent == accent &&
      this.dim == dim &&
      this.auroraOpacity == auroraOpacity &&
      this.ringOpacity == ringOpacity &&
      this.haloOpacity == haloOpacity &&
      (this.lv - lv).abs() < 1 / 64 &&
      this.px == px;
}
