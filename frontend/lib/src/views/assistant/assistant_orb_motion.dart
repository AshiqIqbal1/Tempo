import 'dart:math' as math;

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:tempo/src/views/assistant/assistant_orb_look.dart';

/// How the core of an orb moves in a mood.
enum OrbPulse {
  /// It keeps still (listening and thinking).
  none,

  /// A slow breath, a little smaller to a little bigger (idle, dim).
  breath,

  /// A quick throb while it speaks.
  speak,
}

/// What one mood looks like and how fast it moves: the board's `.o-idle`,
/// `.o-listen`, `.o-think`, `.o-speak` and `.o-dim` rules.
class OrbMoodSpec {
  const OrbMoodSpec({
    required this.auroraSeconds,
    required this.auroraOpacity,
    required this.blobSeconds,
    required this.ringSeconds,
    required this.ringOpacity,
    required this.wave,
    this.pulse = OrbPulse.none,
    this.pulseSeconds = 1,
    this.dim = false,
    this.listens = false,
    this.haloOpacity,
  });

  /// Seconds for one turn of the aurora.
  final double auroraSeconds;
  final double auroraOpacity;

  /// Seconds for one there-and-back of each blob, in the order of [orbBlobs].
  final List<double> blobSeconds;

  /// Seconds for one turn of the ring.
  final double ringSeconds;
  final double ringOpacity;
  final OrbWave wave;
  final OrbPulse pulse;
  final double pulseSeconds;

  /// The grey, darker, Assistant-off look.
  final bool dim;

  /// Whether the voice level swells it.
  final bool listens;

  /// A fixed halo strength; otherwise it follows the voice level.
  final double? haloOpacity;

  /// The board's `lv` for the chat sizes: how strong the halo and the soft
  /// ring are when nobody is talking.
  static const restingLevel = 0.3;

  // The blobs drift on their own beats while idle (ob1 to ob6: 9, 11, 13, 12,
  // 8 and 10 s in the board's paint order) and together while busy.
  static const _idleBlobs = [9.0, 11.0, 13.0, 12.0, 8.0, 10.0];

  static const idle = OrbMoodSpec(
    auroraSeconds: 16,
    auroraOpacity: 0.5,
    blobSeconds: _idleBlobs,
    ringSeconds: 34,
    ringOpacity: 0.6,
    wave: OrbWave.idle,
    pulse: OrbPulse.breath,
    pulseSeconds: 4.4,
  );

  static const listening = OrbMoodSpec(
    auroraSeconds: 11,
    auroraOpacity: 0.5,
    blobSeconds: [6, 6, 6, 6, 6, 6],
    ringSeconds: 34,
    ringOpacity: 1,
    wave: OrbWave.listening,
    listens: true,
  );

  static const thinking = OrbMoodSpec(
    auroraSeconds: 3.2,
    auroraOpacity: 0.85,
    blobSeconds: [4, 4, 4, 4, 4, 4],
    ringSeconds: 11,
    ringOpacity: 1,
    wave: OrbWave.thinking,
  );

  static const speaking = OrbMoodSpec(
    auroraSeconds: 7,
    auroraOpacity: 0.7,
    blobSeconds: [4, 4, 4, 4, 4, 4],
    ringSeconds: 20,
    ringOpacity: 1,
    wave: OrbWave.speaking,
    pulse: OrbPulse.speak,
    pulseSeconds: 1.15,
  );

  static const off = OrbMoodSpec(
    auroraSeconds: 16,
    auroraOpacity: 0.5,
    blobSeconds: _idleBlobs,
    ringSeconds: 34,
    ringOpacity: 0.25,
    wave: OrbWave.idle,
    pulse: OrbPulse.breath,
    pulseSeconds: 4.4,
    dim: true,
    haloOpacity: 0.12,
  );
}

/// How big the orb's core is, as a share of its box, before the voice and the
/// pulse. The board draws every chat size at 0.8 and the big ones a little
/// larger (0.86 at 80 px, 0.9 at 104), so the glow has room around it.
double orbBaseScale(double size, {bool dim = false}) =>
    dim ? 0.8 : 0.8 + 0.1 * ((size - 48) / 56).clamp(0.0, 1.0);

double _smooth(double t) => t * t * (3 - 2 * t);

/// 0 to 1 and back once in a turn, eased at each end like a keyframe
/// animation that goes 0%, 50%, 100%.
double orbThereAndBack(double turns) {
  final x = turns - turns.floorToDouble();
  return _smooth(x < 0.5 ? x * 2 : (1 - x) * 2);
}

/// The scale of the core in a turn of its pulse: `obr` while idle, `osk`
/// while speaking.
double orbPulseScale(OrbPulse pulse, double turns) {
  switch (pulse) {
    case OrbPulse.none:
      return 1;
    case OrbPulse.breath:
      return 0.97 + 0.06 * orbThereAndBack(turns);
    case OrbPulse.speak:
      final x = turns - turns.floorToDouble();
      // 0%: .95, 35%: 1.04, 65%: .98, 100%: .95, each leg eased.
      double leg(double from, double to, double a, double b) =>
          from + (to - from) * _smooth((x - a) / (b - a));
      if (x < 0.35) return leg(0.95, 1.04, 0, 0.35);
      if (x < 0.65) return leg(1.04, 0.98, 0.35, 0.65);
      return leg(0.98, 0.95, 0.65, 1);
  }
}

/// How long the accent takes to glide to a new colour: the board's
/// `transition: --o1 1.1s ease`.
const orbGlide = Duration(milliseconds: 1100);

/// The moving part of one orb: where each of its turning and drifting parts
/// is, the smoothed voice level and the colour it is gliding through. The
/// painter reads it, and repaints whenever it changes.
///
/// Every phase counts turns and only ever grows, so a change of mood changes
/// the speed from where the part is, with no jump.
class OrbFrame extends ChangeNotifier {
  OrbFrame({required Color accent, this.spec = OrbMoodSpec.idle})
    : _accent = accent,
      _glideTo = accent;

  /// The mood, as the painter must draw it.
  OrbMoodSpec spec;

  /// The voice level the orb is swelling towards (0 to 1).
  double levelTarget = 0;

  /// The voice level it has reached.
  double swell = 0;

  /// Turns of each blob, in the order of [orbBlobs].
  final blobs = List<double>.filled(6, 0);

  /// Turns of the aurora, of the ring and of the core's pulse.
  double aurora = 0;
  double ring = 0;
  double pulse = 0;

  Color _accent;
  Color _glideFrom = const Color(0x00000000);
  Color _glideTo;
  double _glide = 1;

  /// The colour as it is now, part way through any glide.
  Color get accent => _accent;

  /// Move everything on by [seconds].
  void advance(double seconds) {
    for (var i = 0; i < 6; i++) {
      blobs[i] += seconds / spec.blobSeconds[i];
    }
    aurora += seconds / spec.auroraSeconds;
    ring += seconds / spec.ringSeconds;
    if (spec.pulse != OrbPulse.none) pulse += seconds / spec.pulseSeconds;
    // The board eases the level with a 90 ms time constant.
    swell += (levelTarget - swell) * math.min(1, seconds * 1000 / 90);
    if (_glide < 1) {
      _glide = math.min(1, _glide + seconds / (orbGlide.inMilliseconds / 1000));
      _accent = _glide >= 1
          ? _glideTo
          : Color.lerp(_glideFrom, _glideTo, Curves.ease.transform(_glide))!;
    }
  }

  /// Head for [colour]: gliding when [glide], otherwise at once.
  void aim(Color colour, {required bool glide}) {
    if (colour == _glideTo && (_glide < 1 || colour == _accent)) return;
    _glideTo = colour;
    if (glide) {
      _glideFrom = _accent;
      _glide = 0;
    } else {
      _glide = 1;
      _accent = colour;
    }
  }

  /// The resting frame: nothing turned, nothing swollen.
  void rest() {
    blobs.fillRange(0, 6, 0);
    aurora = ring = pulse = 0;
    swell = 0;
    levelTarget = 0;
    _glide = 1;
    _accent = _glideTo;
  }

  /// Ask the painter to draw again.
  void changed() => notifyListeners();
}
