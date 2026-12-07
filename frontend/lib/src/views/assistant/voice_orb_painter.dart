import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/animation.dart' show Curves;
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/rendering.dart';

// The voice mode orb, as drawn on the original design board (tempo-assistant-ui
// .html, the .orbv rules, wavePath, orbH and the live frame() loop).
//
// This file holds everything that is not a widget: the wavy ring path, the
// colour mixes, the per-state frame loop (a small pure class stepped by dt),
// the keyframes of the blobs, and the painters. voice_orb.dart owns the
// ticker and the semantics.

// ---------------------------------------------------------------------------
// The ring: wavePath

const List<int> _wvn = [2, 3, 5, 7, 11, 13];
const List<double> _wvw = [1, .8, .5, .3, .18, .1];

/// The points of the wavy ring, copied from the design's `wavePath`: 112
/// points whose radius is a sum of six sines with integer lobe counts, so the
/// line closes. [ph] is the phase, [hf] scales the three finest sines, and
/// [dir] -1 runs the sines the other way round.
List<Offset> wavePoints(
  double ph, {
  required double base,
  required double amp,
  required double seed,
  double hf = 1,
  double dir = 1,
}) {
  const n = 112;
  final w = [for (var i = 0; i < 6; i++) _wvw[i] * (i > 2 ? hf : 1)];
  var ws = 0.0;
  for (final x in w) {
    ws += x;
  }
  final out = <Offset>[];
  for (var j = 0; j < n; j++) {
    final th = j / n * 6.2832;
    var v = 0.0;
    for (var i = 0; i < 6; i++) {
      v +=
          w[i] *
          math.sin(
            _wvn[i] * th +
                seed * (i + 1.3) +
                ph * (.55 + .3 * i) * (i.isOdd ? -1 : 1) * dir,
          );
    }
    final r = base + amp * 2.1 * v / ws;
    out.add(Offset(r * math.cos(th), r * math.sin(th)));
  }
  return out;
}

/// [wavePoints] as a closed path, in the ring's own units (viewBox -100..100).
Path wavePath(
  double ph, {
  required double base,
  required double amp,
  required double seed,
  double hf = 1,
  double dir = 1,
}) {
  final pts = wavePoints(
    ph,
    base: base,
    amp: amp,
    seed: seed,
    hf: hf,
    dir: dir,
  );
  final path = Path()..moveTo(pts.first.dx, pts.first.dy);
  for (var i = 1; i < pts.length; i++) {
    path.lineTo(pts[i].dx, pts[i].dy);
  }
  return path..close();
}

// ---------------------------------------------------------------------------
// Colours

const Color _white = Color(0xFFFFFFFF);
const Color _black = Color(0xFF000000);

/// CSS `color-mix(in srgb, a pa%, b)`: [pa] of [a] and the rest of [b].
Color mixSrgb(Color a, double pa, Color b) {
  final pb = 1 - pa;
  return Color.from(
    alpha: 1,
    red: a.r * pa + b.r * pb,
    green: a.g * pa + b.g * pb,
    blue: a.b * pa + b.b * pb,
  );
}

double _toLinear(double c) =>
    c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

double _fromLinear(double c) {
  final x = c.clamp(0.0, 1.0);
  return x <= 0.0031308 ? x * 12.92 : 1.055 * math.pow(x, 1 / 2.4) - 0.055;
}

List<double> _toOklab(Color c) {
  final r = _toLinear(c.r), g = _toLinear(c.g), b = _toLinear(c.b);
  final l = math.pow(
    0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b,
    1 / 3,
  );
  final m = math.pow(
    0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b,
    1 / 3,
  );
  final s = math.pow(
    0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b,
    1 / 3,
  );
  return [
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
  ];
}

Color _fromOklab(double bigL, double a, double b) {
  final l = math.pow(bigL + 0.3963377774 * a + 0.2158037573 * b, 3).toDouble();
  final m = math.pow(bigL - 0.1055613458 * a - 0.0638541728 * b, 3).toDouble();
  final s = math.pow(bigL - 0.0894841775 * a - 1.2914855480 * b, 3).toDouble();
  return Color.from(
    alpha: 1,
    red: _fromLinear(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
    green: _fromLinear(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
    blue: _fromLinear(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s),
  );
}

/// CSS `color-mix(in oklab, a pa%, b)`. A result outside sRGB is clipped per
/// channel, as the browser does when it paints.
Color mixOklab(Color a, double pa, Color b) {
  final x = _toOklab(a), y = _toOklab(b);
  final pb = 1 - pa;
  return _fromOklab(
    x[0] * pa + y[0] * pb,
    x[1] * pa + y[1] * pb,
    x[2] * pa + y[2] * pb,
  );
}

/// The colours the orb is drawn with, all derived from the cover accent
/// exactly as the design's `.orbv` rules derive them.
class OrbPalette {
  const OrbPalette._(this.o1, this.o2, this.o3, this.o4, this.b6);

  factory OrbPalette.fromAccent(Color accent) {
    final o1 = accent.withValues(alpha: 1);
    return OrbPalette._(
      o1,
      mixSrgb(o1, .38, _white),
      mixSrgb(o1, .50, const Color(0xFF14082A)),
      mixOklab(o1, .55, const Color(0xFF5B8CFF)),
      mixOklab(o1, .42, const Color(0xFFFFB04A)),
    );
  }

  /// The accent itself (--o1).
  final Color o1;

  /// A pale tint (--o2): the first blob and the ring's far end.
  final Color o2;

  /// A deep shade (--o3): the second blob.
  final Color o3;

  /// A cool shift (--o4): the third blob and the ring's near end.
  final Color o4;

  /// A warm shift: the sixth blob.
  final Color b6;
}

// ---------------------------------------------------------------------------
// Looks and the per-state frame loop

/// The six looks of the orb. `hear` is listening with words coming in; `dim`
/// is the paused orb with the microphone off.
enum OrbLook { listen, hear, think, speak, pause, dim }

/// The ring setting per look, the design's WS: [base amplitude, amplitude per
/// level, phase speed per second, hf].
const Map<OrbLook, List<double>> orbRingSettings = {
  OrbLook.listen: [.5, 1.0, .5, .9],
  OrbLook.hear: [.7, 1.8, 1.1, .9],
  OrbLook.think: [.4, .3, .9, .3],
  OrbLook.speak: [.7, 1.8, .8, .9],
  OrbLook.pause: [.1, 0, .06, .7],
  OrbLook.dim: [.1, 0, .06, .7],
};

/// The ring of a still orb (no animation), the design's static WAMP:
/// [amplitude, hf].
const Map<OrbLook, List<double>> orbStillRing = {
  OrbLook.listen: [.6, .9],
  OrbLook.hear: [.6, .9],
  OrbLook.think: [.5, .3],
  OrbLook.speak: [1.1, .9],
  OrbLook.pause: [.1, 1],
  OrbLook.dim: [.2, 1],
};

/// The swell of a still orb: .8, or .62 paused and .7 with the mic off.
double orbStillK(OrbLook look) => switch (look) {
  OrbLook.pause => .62,
  OrbLook.dim => .7,
  _ => .8,
};

/// The level target and the swell k a look asks for at time [t] seconds, the
/// design's `frame()`. [level] is the real microphone level (0..1) and only
/// the `hear` look reads it.
({double target, double k}) orbTargets(OrbLook look, double t, double level) {
  switch (look) {
    case OrbLook.listen:
      final target = .12 + .1 * (math.sin(t * 2.1) * .5 + .5);
      return (target: target, k: .74 + .1 * target);
    case OrbLook.hear:
      final target = (.35 + .6 * level).clamp(0.0, 1.0);
      return (target: target, k: .78 + .2 * target);
    case OrbLook.think:
      return (target: .18, k: .72 + .02 * math.sin(t * 2));
    case OrbLook.speak:
      final w = math.sin(t * 7.1).abs() * (.6 + .4 * math.sin(t * 1.9 + 1));
      final target = .3 + .65 * w;
      return (target: target, k: .8 + .16 * target);
    case OrbLook.pause:
      return (target: 0, k: .62);
    case OrbLook.dim:
      return (target: 0, k: .7);
  }
}

/// A piecewise value with ease-in-out between keyframes, as CSS does for
/// `animation-timing-function: ease-in-out`. [phase] is 0..1.
double orbKeyframes(List<double> times, List<double> values, double phase) {
  final p = phase - phase.floorToDouble();
  for (var i = 1; i < times.length; i++) {
    if (p <= times[i]) {
      final span = times[i] - times[i - 1];
      final e = Curves.easeInOut.transform(
        ((p - times[i - 1]) / span).clamp(0.0, 1.0),
      );
      return values[i - 1] + (values[i] - values[i - 1]) * e;
    }
  }
  return values.last;
}

/// The speaking core pulse (`osk`, 1.15 s): a factor on k.
double orbSpeakPulse(double phase) =>
    orbKeyframes(const [0, .35, .65, 1], const [.95, 1.04, .98, .95], phase);

/// The mic-off breathing (`obr`, 4.4 s): a factor on k.
double orbBreath(double phase) =>
    orbKeyframes(const [0, .5, 1], const [.97, 1.03, .97], phase);

const List<double> _identityFilter = [
  1, 0, 0, 0, 0, //
  0, 1, 0, 0, 0,
  0, 0, 1, 0, 0,
  0, 0, 0, 1, 0,
];

List<double> _brightness(List<double> m, double b) => [
  for (var i = 0; i < 20; i++) (i < 15 && i % 5 != 4) ? m[i] * b : m[i],
];

/// The colour matrix (Flutter order, 4 x 5) for the core of a look: the
/// design's `saturate(.5) brightness(.7)` paused and `grayscale(1)
/// brightness(.55)` with the mic off. The identity for the others.
List<double> orbFilterFor(OrbLook look) {
  switch (look) {
    case OrbLook.pause:
      const s = .5;
      return _brightness([
        .213 + .787 * s, .715 - .715 * s, .072 - .072 * s, 0, 0, //
        .213 - .213 * s, .715 + .285 * s, .072 - .072 * s, 0, 0,
        .213 - .213 * s, .715 - .715 * s, .072 + .928 * s, 0, 0,
        0, 0, 0, 1, 0,
      ], .7);
    case OrbLook.dim:
      return _brightness([
        .2126, .7152, .0722, 0, 0, //
        .2126, .7152, .0722, 0, 0,
        .2126, .7152, .0722, 0, 0,
        0, 0, 0, 1, 0,
      ], .55);
    default:
      return _identityFilter;
  }
}

bool orbFilterIsIdentity(List<double> m) {
  for (var i = 0; i < 20; i++) {
    if ((m[i] - _identityFilter[i]).abs() > .004) return false;
  }
  return true;
}

/// Seconds per turn of the aurora, and its opacity, by look.
double orbAuroraSeconds(OrbLook look) => switch (look) {
  OrbLook.think => 3.2,
  OrbLook.speak => 7,
  OrbLook.listen || OrbLook.hear => 11,
  _ => 16,
};

double orbAuroraOpacity(OrbLook look) => switch (look) {
  OrbLook.think => .85,
  OrbLook.speak => .7,
  _ => .5,
};

/// The blob durations by look: 4 s speaking and thinking, 6 s listening, the
/// blob's own otherwise.
double orbBlobSeconds(OrbLook look, OrbBlob blob) => switch (look) {
  OrbLook.think || OrbLook.speak => 4,
  OrbLook.listen || OrbLook.hear => 6,
  _ => blob.seconds,
};

/// Which palette colour a blob takes.
enum OrbBlobColor { o2, o3, o4, b6, white }

/// One soft blob inside the core, with its keyframe (the pose at 50%; the
/// pose at 0% and 100% is the blob at rest).
class OrbBlob {
  const OrbBlob({
    required this.color,
    required this.w,
    required this.h,
    required this.left,
    required this.top,
    required this.opacity,
    required this.blur,
    required this.seconds,
    required this.dx,
    required this.dy,
    this.scale = 1,
    this.rot0 = 0,
    this.rot1 = 0,
  });

  final OrbBlobColor color;

  /// Size, position and blur as fractions of the orb box (the design's sz).
  final double w, h, left, top, blur;
  final double opacity;

  /// Seconds per cycle, at rest in the design.
  final double seconds;

  /// The pose at 50%: translation as a fraction of the blob's own box, scale,
  /// and rotation in degrees (rot0 at rest).
  final double dx, dy, scale, rot0, rot1;

  /// The pose after [phase] (0..1) of a cycle: translate and scale about the
  /// blob's centre, and the rotation in radians.
  ({double dx, double dy, double scale, double rot}) pose(double phase) {
    final e = orbKeyframes(const [0, .5, 1], const [0, 1, 0], phase);
    return (
      dx: dx * e,
      dy: dy * e,
      scale: 1 + (scale - 1) * e,
      rot: (rot0 + (rot1 - rot0) * e) * math.pi / 180,
    );
  }
}

/// The blobs, in paint order (the markup order b1, b2, b3, b6, b4, b5).
const List<OrbBlob> orbBlobs = [
  OrbBlob(
    color: OrbBlobColor.o2,
    w: .78,
    h: .60,
    left: -.12,
    top: -.10,
    opacity: .95,
    blur: .058,
    seconds: 9,
    dx: .24,
    dy: .16,
    scale: 1.14,
  ),
  OrbBlob(
    color: OrbBlobColor.o3,
    w: .90,
    h: .66,
    left: .14,
    top: .46,
    opacity: .9,
    blur: .058,
    seconds: 11,
    dx: -.24,
    dy: -.18,
    scale: 1.1,
  ),
  OrbBlob(
    color: OrbBlobColor.o4,
    w: .62,
    h: .62,
    left: .46,
    top: -.08,
    opacity: .85,
    blur: .058,
    seconds: 13,
    dx: -.22,
    dy: .24,
    scale: .9,
  ),
  OrbBlob(
    color: OrbBlobColor.b6,
    w: .54,
    h: .54,
    left: .38,
    top: .48,
    opacity: .7,
    blur: .058,
    seconds: 12,
    dx: -.30,
    dy: -.18,
    scale: 1.15,
  ),
  OrbBlob(
    color: OrbBlobColor.white,
    w: .74,
    h: .30,
    left: .02,
    top: .32,
    opacity: .62,
    blur: .05,
    seconds: 8,
    dx: .16,
    dy: .22,
    rot0: -24,
    rot1: -2,
  ),
  OrbBlob(
    color: OrbBlobColor.white,
    w: .48,
    h: .16,
    left: .34,
    top: .60,
    opacity: .42,
    blur: .045,
    seconds: 10,
    dx: -.26,
    dy: -.14,
    rot0: 16,
    rot1: 30,
  ),
];

/// An offset that starts where the last value ended and dies away, so a change
/// of look glides instead of jumping.
class _Glide {
  double offset = 0;

  void jump(double from, double to) => offset = from - to;

  double step(double dtMs) {
    offset *= math.exp(-dtMs / 150);
    if (offset.abs() < 1e-5) offset = 0;
    return offset;
  }
}

/// The design's frame loop for one orb, with no Flutter in it: call [step]
/// with the elapsed milliseconds and read the numbers back.
///
/// Per look it eases the level lv toward its target, derives the swell k,
/// moves the ring (amplitude, detail, phase), advances the blobs, the aurora
/// and the core pulse, and eases the core filter.
class OrbDynamics {
  OrbDynamics();

  /// Seconds since the first step.
  double time = 0;

  /// The eased level (--lv).
  double lv = 0;

  /// The swell (--k): the scale of the halo, the ring and the core.
  double k = .62;

  /// The extra factor on the core's scale: the speaking pulse or the mic-off
  /// breath, 1 otherwise.
  double coreMul = 1;

  /// Ring amplitude, detail and phase.
  double wAmp = 0, wHf = 1, wPh = 0;

  /// Where each blob is in its cycle (0..1), in [orbBlobs] order.
  final List<double> blobPhase = List.filled(orbBlobs.length, 0);

  /// The aurora's turn (0..1) and opacity.
  double auroraTurn = 0, auroraOpacity = .5;

  /// The core's colour matrix, eased toward the look's.
  List<double> filter = _identityFilter;

  OrbLook? _look;
  double _levelSm = 0;
  double _corePhase = 0;
  final _kGlide = _Glide(), _mulGlide = _Glide();

  /// The look the last step used, if any.
  OrbLook? get look => _look;

  /// Moves everything on by [dtMs] milliseconds in [look]. [level] is the real
  /// microphone level, read only while hearing; it is smoothed a little (50 ms)
  /// so a level that arrives a few times a second does not step the swell.
  void step(OrbLook look, double dtMs, {double level = 0}) {
    final ws = orbRingSettings[look]!;
    final first = _look == null;
    time += dtMs / 1000;
    _levelSm += (level.clamp(0.0, 1.0) - _levelSm) * math.min(1, dtMs / 50);

    final tg = orbTargets(look, time, _levelSm);
    final mulRaw = _coreFactor(look);
    final changed = !first && look != _look;
    if (changed) {
      _kGlide.jump(k, tg.k);
      _mulGlide.jump(coreMul, mulRaw);
      if (look == OrbLook.speak || look == OrbLook.dim) _corePhase = 0;
    }
    if (first) {
      wAmp = math.min(1.9, ws[0]);
      wHf = ws[3];
      auroraOpacity = orbAuroraOpacity(look);
      filter = orbFilterFor(look);
    }
    _look = look;

    lv += (tg.target - lv) * math.min(1, dtMs / 90);
    final aT = math.min(1.9, ws[0] + ws[1] * lv);
    wAmp += (aT - wAmp) * math.min(1, dtMs / 90);
    wHf += (ws[3] - wHf) * math.min(1, dtMs / 400);
    wPh += dtMs / 1000 * ws[2];

    for (var i = 0; i < blobPhase.length; i++) {
      final cycle = dtMs / 1000 / orbBlobSeconds(look, orbBlobs[i]);
      blobPhase[i] = (blobPhase[i] + cycle) % 1;
    }
    auroraTurn = (auroraTurn + dtMs / 1000 / orbAuroraSeconds(look)) % 1;
    auroraOpacity +=
        (orbAuroraOpacity(look) - auroraOpacity) * math.min(1, dtMs / 250);

    if (look == OrbLook.speak) {
      _corePhase = (_corePhase + dtMs / 1150) % 1;
    } else if (look == OrbLook.dim) {
      _corePhase = (_corePhase + dtMs / 4400) % 1;
    }

    k = tg.k + _kGlide.step(dtMs);
    coreMul = _coreFactor(look) + _mulGlide.step(dtMs);

    final goal = orbFilterFor(look);
    final f = math.min(1, dtMs / 160);
    filter = [
      for (var i = 0; i < 20; i++) filter[i] + (goal[i] - filter[i]) * f,
    ];
  }

  double _coreFactor(OrbLook look) => switch (look) {
    OrbLook.speak => orbSpeakPulse(_corePhase),
    OrbLook.dim => orbBreath(_corePhase),
    _ => 1,
  };

  /// Settles on the still orb of [look] (reduced motion): no animation, k .8
  /// (.62 paused, .7 with the mic off), level .3, the ring drawn once, the
  /// blobs and the aurora at rest, the core filter in place.
  void settle(OrbLook look) {
    final ring = orbStillRing[look]!;
    _look = null;
    _levelSm = 0;
    _corePhase = 0;
    _kGlide.offset = 0;
    _mulGlide.offset = 0;
    lv = .3;
    k = orbStillK(look);
    coreMul = 1;
    wAmp = ring[0];
    wHf = ring[1];
    wPh = 0;
    for (var i = 0; i < blobPhase.length; i++) {
      blobPhase[i] = 0;
    }
    auroraTurn = 0;
    auroraOpacity = orbAuroraOpacity(look);
    filter = orbFilterFor(look);
  }
}

// ---------------------------------------------------------------------------
// The state the painters read

/// What the three painters of one orb share: the dynamics, the accent (with
/// its glide) and the look. It notifies after every change, so the painters
/// repaint without the widget tree rebuilding.
class OrbSim extends ChangeNotifier {
  OrbSim(Color accent)
    : _from = accent.withValues(alpha: 1),
      _to = accent.withValues(alpha: 1),
      _palette = OrbPalette.fromAccent(accent);

  /// How long the accent takes to glide to a new cover colour.
  static const double glideMs = 1100;

  final OrbDynamics dyn = OrbDynamics();

  OrbLook look = OrbLook.listen;
  bool small = false;

  /// The real microphone level, 0..1.
  double level = 0;

  Color _from, _to;
  double _glide = glideMs;
  OrbPalette _palette;

  /// The accent now: between the old and the new one while it glides, with
  /// the CSS `ease` curve.
  Color get accent {
    if (_glide >= glideMs) return _to;
    final t = Curves.ease.transform(_glide / glideMs);
    return Color.lerp(_from, _to, t)!;
  }

  /// The palette of [accent], rebuilt only when the colour changes.
  OrbPalette get palette {
    final a = accent;
    if (a != _palette.o1) _palette = OrbPalette.fromAccent(a);
    return _palette;
  }

  /// Takes a new accent: gliding from the current colour, or at once.
  void setAccent(Color accent, {required bool glide}) {
    final next = accent.withValues(alpha: 1);
    if (next == _to) return;
    _from = glide ? this.accent : next;
    _to = next;
    _glide = glide ? 0 : glideMs;
  }

  /// One frame of motion. A long frame (a stall) moves the colour glide by
  /// its real length but the orb by at most 100 ms, so the ring is not thrown
  /// about.
  void advance(double dtMs) {
    if (_glide < glideMs) _glide += dtMs;
    dyn.step(look, math.min(dtMs, 100), level: level);
    notifyListeners();
  }

  /// The still orb (no motion): see [OrbDynamics.settle].
  void settle() {
    _glide = glideMs;
    _from = _to;
    dyn.settle(look);
    notifyListeners();
  }

  /// Asks the painters to draw again without moving anything.
  void repaint() => notifyListeners();
}

// ---------------------------------------------------------------------------
// The painters

/// The three layers of the orb, in paint order.
enum OrbLayer { halo, ring, core }

/// Paints one layer of the orb into a box of the orb's size. The layers paint
/// outside the box (the halo is 148% of it, the ring 150%, and the core's glow
/// spreads further), so nothing around it may clip.
class VoiceOrbPainter extends CustomPainter {
  VoiceOrbPainter({required this.sim, required this.layer})
    : super(repaint: sim);

  final OrbSim sim;
  final OrbLayer layer;

  @override
  void paint(Canvas canvas, Size size) {
    final sz = math.min(size.width, size.height);
    if (sz <= 0) return;
    final c = Offset(size.width / 2, size.height / 2);
    switch (layer) {
      case OrbLayer.halo:
        _halo(canvas, sz, c);
      case OrbLayer.ring:
        _ring(canvas, sz, c);
      case OrbLayer.core:
        _core(canvas, sz, c);
    }
  }

  @override
  bool shouldRepaint(VoiceOrbPainter old) =>
      old.sim != sim || old.layer != layer;

  // inset -24%, closest-side radial gradient from o1 at 60% to transparent at
  // 74%, opacity .34 + lv x .45 (.12 with the mic off), scaled by k.
  void _halo(Canvas canvas, double sz, Offset c) {
    final dyn = sim.dyn;
    final o1 = sim.palette.o1;
    final opacity = sim.look == OrbLook.dim ? .12 : .34 + dyn.lv * .45;
    final r = sz * .74;
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.scale(dyn.k);
    canvas.drawCircle(
      Offset.zero,
      r,
      Paint()
        ..shader = ui.Gradient.radial(
          Offset.zero,
          r,
          [o1.withValues(alpha: .6 * opacity), o1.withValues(alpha: 0)],
          const [0, .74],
        ),
    );
    canvas.restore();
  }

  // The SVG: 150% of the box, viewBox -100..100, scaled by k, the three paths
  // w3 (glow), w2 (outer thin) and w1 (the line) in a group turned by wPh x 16
  // degrees.
  void _ring(Canvas canvas, double sz, Offset c) {
    final dyn = sim.dyn;
    final p = sim.palette;
    final amp = dyn.wAmp * (sim.small ? 2.6 : 1);
    final d1 = wavePath(dyn.wPh, base: 76, amp: amp, seed: 1.3, hf: dyn.wHf);
    final d2 = wavePath(
      dyn.wPh + 2,
      base: 85 + dyn.lv * 3,
      amp: amp * .5,
      seed: 4.6,
      hf: dyn.wHf,
      dir: -1,
    );
    final groupOpacity = (sim.look == OrbLook.pause || sim.look == OrbLook.dim)
        ? .25
        : 1.0;
    Shader gradient(double alpha) => ui.Gradient.linear(
      const Offset(-70, -70),
      const Offset(70, 70),
      [
        p.o4.withValues(alpha: alpha),
        p.o1.withValues(alpha: alpha),
        p.o2.withValues(alpha: alpha),
      ],
      const [0, .5, 1],
    );
    Paint stroke(double width) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = width;

    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.scale(dyn.k * 1.5 * sz / 200);
    if (groupOpacity < 1) {
      canvas.saveLayer(
        Rect.fromCircle(center: Offset.zero, radius: 140),
        Paint()..color = _black.withValues(alpha: groupOpacity),
      );
    }
    canvas.rotate(dyn.wPh * 16 * math.pi / 180);
    canvas.drawPath(
      d1,
      stroke(4.5)
        ..shader = gradient(.22 + dyn.lv * .55)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.4),
    );
    canvas.drawPath(d2, stroke(.7)..color = p.o2.withValues(alpha: .7 * .5));
    canvas.drawPath(d1, stroke(1.5)..shader = gradient(1));
    if (groupOpacity < 1) canvas.restore();
    canvas.restore();
  }

  void _core(Canvas canvas, double sz, Offset c) {
    final dyn = sim.dyn;
    final p = sim.palette;
    final filtered = !orbFilterIsIdentity(dyn.filter);
    if (filtered) {
      canvas.saveLayer(
        Rect.fromCircle(center: c, radius: sz),
        Paint()..colorFilter = ColorFilter.matrix(dyn.filter),
      );
    }
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.scale(dyn.k * dyn.coreMul);
    canvas.translate(-sz / 2, -sz / 2);

    final box = Rect.fromLTWH(0, 0, sz, sz);
    final mid = box.center;

    // Outer glow: 0 0 80px o1 at 42%.
    canvas.drawCircle(
      mid,
      sz / 2,
      Paint()
        ..color = p.o1.withValues(alpha: .42)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 40),
    );
    // The ball: radial gradient 100% 100% at the centre, so its radius is the
    // whole box width and the rim sits half way along it.
    canvas.drawCircle(
      mid,
      sz / 2,
      Paint()
        ..shader = ui.Gradient.radial(mid, sz, [
          mixSrgb(p.o1, .9, _white),
          mixSrgb(p.o1, .48, _black),
        ]),
    );

    canvas.save();
    canvas.clipRRect(RRect.fromRectXY(box, sz / 2, sz / 2));
    // Inset shadows (the dark one is listed first, so it is on top), under
    // the blobs as in CSS.
    _inset(canvas, box, _white.withValues(alpha: .22), 14, 17);
    _inset(canvas, box, _black.withValues(alpha: .30), -24, 23);

    for (var i = 0; i < orbBlobs.length; i++) {
      _blob(canvas, sz, p, orbBlobs[i], dyn.blobPhase[i]);
    }
    _aurora(canvas, sz, p, mid);
    _gloss(canvas, sz);
    canvas.restore();

    canvas.restore();
    if (filtered) canvas.restore();
  }

  // box-shadow: inset 0 [dy]px [2 sigma]px colour. The shadow is the outside
  // of the box's circle moved by dy and blurred, kept inside the circle.
  void _inset(Canvas canvas, Rect box, Color color, double dy, double sigma) {
    final reach = sigma * 3 + dy.abs();
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(box.inflate(reach))
      ..addOval(box.shift(Offset(0, dy)));
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma),
    );
  }

  void _blob(Canvas canvas, double sz, OrbPalette p, OrbBlob b, double phase) {
    final color = switch (b.color) {
      OrbBlobColor.o2 => p.o2,
      OrbBlobColor.o3 => p.o3,
      OrbBlobColor.o4 => p.o4,
      OrbBlobColor.b6 => p.b6,
      OrbBlobColor.white => _white,
    };
    final pose = b.pose(phase);
    final w = b.w * sz, h = b.h * sz;
    canvas.save();
    canvas.translate((b.left + b.w / 2) * sz, (b.top + b.h / 2) * sz);
    canvas.rotate(pose.rot);
    canvas.translate(pose.dx * w, pose.dy * h);
    canvas.scale(pose.scale);
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: w, height: h),
      Paint()
        ..color = color.withValues(alpha: b.opacity)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, b.blur * sz),
    );
    canvas.restore();
  }

  // inset -22%, a conic sweep, blurred by sz x .07, blended with screen at
  // the look's opacity, turning once per 16 s (3.2 thinking, 7 speaking, 11
  // listening). The blur needs the real pixels, so it is a layer.
  void _aurora(Canvas canvas, double sz, OrbPalette p, Offset mid) {
    final dyn = sim.dyn;
    final side = sz * 1.44;
    final rect = Rect.fromCenter(
      center: Offset.zero,
      width: side,
      height: side,
    );
    final o2 = p.o2, o4 = p.o4;
    canvas.save();
    canvas.translate(mid.dx, mid.dy);
    // A CSS conic gradient starts at the top; a sweep starts at 3 o'clock, so
    // the quarter turn is in the canvas (a start angle would wrap badly).
    canvas.rotate(dyn.auroraTurn * 2 * math.pi - math.pi / 2);
    canvas.saveLayer(
      rect,
      Paint()
        ..blendMode = BlendMode.screen
        ..color = _white.withValues(alpha: dyn.auroraOpacity)
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: sz * .07,
          sigmaY: sz * .07,
          tileMode: TileMode.decal,
        ),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.sweep(
          Offset.zero,
          [
            o2.withValues(alpha: 0),
            o2.withValues(alpha: .75),
            o2.withValues(alpha: 0),
            o4.withValues(alpha: 0),
            o4.withValues(alpha: .7),
            o4.withValues(alpha: 0),
            o4.withValues(alpha: 0),
            o4.withValues(alpha: 0),
          ],
          const [0, .14, .30, .30, .54, .76, .76, 1],
        ),
    );
    canvas.restore();
    canvas.restore();
  }

  // Two radial gradients: the white highlight at the top left over a dark
  // shade at the bottom.
  void _gloss(Canvas canvas, double sz) {
    void ellipse(Offset at, double rx, double ry, Color from, double stop) {
      canvas.save();
      canvas.translate(at.dx, at.dy);
      canvas.scale(rx, ry);
      canvas.drawCircle(
        Offset.zero,
        1,
        Paint()
          ..shader = ui.Gradient.radial(
            Offset.zero,
            1,
            [from, from.withValues(alpha: 0)],
            [0, stop],
          ),
      );
      canvas.restore();
    }

    ellipse(
      Offset(sz * .5, sz * 1.1),
      sz,
      sz,
      _black.withValues(alpha: .35),
      .6,
    );
    ellipse(
      Offset(sz * .34, sz * .18),
      sz * .6,
      sz * .4,
      _white.withValues(alpha: .55),
      .7,
    );
  }
}
