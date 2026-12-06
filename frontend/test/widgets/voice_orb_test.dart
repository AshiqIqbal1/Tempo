import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/voice_orb.dart';
import 'package:tempo/src/views/assistant/voice_orb_painter.dart';

const _orange = Color(0xFFFF5A36);
const _teal = Color(0xFF3FD6D3);

Widget _orb(
  OrbPhase phase, {
  double level = 0,
  bool hearing = false,
  bool micOff = false,
  double size = 250,
  bool small = false,
  bool reduceMotion = false,
  VoidCallback? onTap,
  Color accent = _orange,
}) => MaterialApp(
  theme: buildTempoTheme(),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
    child: child!,
  ),
  home: Scaffold(
    body: Center(
      child: VoiceOrb(
        phase: phase,
        level: level,
        hearing: hearing,
        micOff: micOff,
        size: size,
        small: small,
        accent: accent,
        onTap: onTap,
      ),
    ),
  ),
);

/// The state the three painters of the orb on screen share.
OrbSim _sim(WidgetTester tester, [String key = 'voice-orb-core']) =>
    (tester.widget<CustomPaint>(find.byKey(Key(key))).painter!
            as VoiceOrbPainter)
        .sim;

Future<void> _frames(WidgetTester tester, int ms) async {
  for (var t = 0; t < ms; t += 16) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// A colour as 0..255 channels.
List<double> _rgb(Color c) => [c.r * 255, c.g * 255, c.b * 255];

void _expectRgb(Color actual, List<int> expected, {double tol = 1.5}) {
  final got = _rgb(actual);
  for (var i = 0; i < 3; i++) {
    expect(got[i], closeTo(expected[i], tol), reason: 'channel $i of $actual');
  }
}

/// Steps [d] for [seconds] in 16 ms frames, calling [each] after every step.
OrbDynamics _run(
  OrbLook look,
  double seconds, {
  double level = 0,
  OrbDynamics? from,
  void Function(OrbDynamics d)? each,
}) {
  final d = from ?? OrbDynamics();
  for (var t = 0.0; t < seconds * 1000; t += 16) {
    d.step(look, 16, level: level);
    each?.call(d);
  }
  return d;
}

// Reference for the ring: wavePath of the design board (board.js lines 30-33),
// run in node for three parameter sets. The JS rounds to one decimal.
final _wave =
    <
      ({
        String name,
        double phase,
        List<Offset> Function(double) build,
        String d,
      })
    >[
      (
        name: 'phase 0, base 76, amp .6, seed 1.3, hf .9',
        phase: 0,
        build: (p) => wavePoints(p, base: 76, amp: .6, seed: 1.3, hf: .9),
        d: 'M76.3 0.0L76.1 4.3L75.7 8.5L75.1 12.8L74.2 16.9L73.1 21.1L71.8 25.1L70.2 29.1L68.5 33.0L66.5 36.8L64.3 40.4L61.9 43.9L59.3 47.3L56.5 50.5L53.6 53.6L50.4 56.4L47.2 59.2L43.8 61.7L40.3 64.1L36.6 66.2L32.8 68.2L29.0 70.0L25.0 71.5L21.0 72.8L16.8 73.8L12.7 74.6L8.5 75.2L4.2 75.5L-0.0 75.7L-4.2 75.6L-8.5 75.3L-12.7 74.9L-16.9 74.2L-21.1 73.2L-25.2 71.9L-29.2 70.4L-33.0 68.6L-36.8 66.6L-40.5 64.4L-44.0 62.0L-47.4 59.4L-50.6 56.6L-53.6 53.6L-56.5 50.5L-59.1 47.2L-61.6 43.7L-63.9 40.2L-66.1 36.5L-68.1 32.8L-70.0 29.0L-71.7 25.1L-73.2 21.1L-74.4 17.0L-75.4 12.8L-76.1 8.6L-76.5 4.3L-76.6 -0.0L-76.5 -4.3L-76.2 -8.6L-75.6 -12.8L-74.7 -17.1L-73.7 -21.2L-72.3 -25.3L-70.7 -29.3L-68.9 -33.2L-66.8 -36.9L-64.6 -40.6L-62.2 -44.1L-59.6 -47.5L-56.8 -50.8L-53.8 -53.8L-50.7 -56.7L-47.4 -59.4L-43.9 -61.9L-40.4 -64.2L-36.6 -66.3L-32.8 -68.2L-28.9 -69.8L-24.9 -71.3L-20.9 -72.5L-16.8 -73.5L-12.6 -74.4L-8.4 -75.0L-4.2 -75.4L0.0 -75.5L4.2 -75.3L8.4 -74.9L12.6 -74.2L16.7 -73.3L20.8 -72.2L24.8 -70.9L28.8 -69.5L32.7 -67.9L36.5 -66.1L40.3 -64.1L43.9 -61.8L47.3 -59.4L50.7 -56.7L53.9 -53.9L57.0 -50.9L59.9 -47.8L62.7 -44.5L65.2 -41.0L67.5 -37.3L69.4 -33.4L71.1 -29.4L72.5 -25.4L73.6 -21.2L74.6 -17.0L75.3 -12.8L75.9 -8.5L76.2 -4.3Z',
      ),
      (
        name: 'phase 2.5, base 85, amp 1.8, seed 4.6, hf .3, dir -1',
        phase: 2.5,
        build: (p) =>
            wavePoints(p, base: 85, amp: 1.8, seed: 4.6, hf: .3, dir: -1),
        d: 'M83.4 0.0L83.7 4.7L83.6 9.4L83.4 14.2L82.8 18.9L82.0 23.6L80.8 28.3L79.3 32.9L77.5 37.3L75.3 41.6L72.8 45.7L70.0 49.7L66.9 53.4L63.6 56.9L60.2 60.2L56.6 63.3L52.8 66.2L49.0 69.0L45.0 71.6L40.9 74.1L36.8 76.4L32.5 78.5L28.1 80.4L23.6 82.0L19.0 83.4L14.4 84.5L9.6 85.3L4.8 85.8L-0.0 86.0L-4.8 85.9L-9.6 85.6L-14.4 84.9L-19.2 83.9L-23.8 82.6L-28.3 81.0L-32.8 79.1L-37.1 77.1L-41.3 74.8L-45.5 72.4L-49.5 69.8L-53.4 66.9L-57.1 63.9L-60.6 60.6L-63.9 57.1L-67.0 53.4L-69.8 49.5L-72.4 45.5L-74.9 41.4L-77.1 37.1L-79.1 32.8L-80.7 28.3L-82.1 23.6L-83.0 18.9L-83.6 14.2L-83.9 9.4L-83.8 4.7L-83.5 -0.0L-83.0 -4.7L-82.3 -9.3L-81.3 -13.8L-80.1 -18.3L-78.8 -22.7L-77.2 -27.0L-75.5 -31.3L-73.7 -35.5L-71.8 -39.7L-69.8 -43.9L-67.6 -48.0L-65.2 -52.0L-62.6 -56.0L-59.8 -59.8L-56.7 -63.5L-53.4 -67.0L-49.8 -70.2L-46.0 -73.2L-41.9 -75.9L-37.7 -78.3L-33.3 -80.3L-28.7 -82.1L-24.1 -83.6L-19.4 -84.9L-14.6 -85.8L-9.7 -86.5L-4.9 -86.9L0.0 -87.0L4.9 -86.9L9.7 -86.4L14.5 -85.6L19.3 -84.6L24.0 -83.4L28.7 -81.9L33.2 -80.1L37.6 -78.0L41.8 -75.6L45.8 -72.9L49.6 -70.0L53.2 -66.7L56.6 -63.4L59.8 -59.8L62.9 -56.2L65.7 -52.4L68.3 -48.4L70.6 -44.4L72.7 -40.2L74.6 -35.9L76.2 -31.6L77.7 -27.2L79.0 -22.8L80.2 -18.3L81.3 -13.8L82.2 -9.3L82.9 -4.7Z',
      ),
      (
        name: 'phase 7.3, base 76, amp 1.9, seed 1.9, hf 1',
        phase: 7.3,
        build: (p) => wavePoints(p, base: 76, amp: 1.9, seed: 1.9),
        d: 'M75.3 0.0L75.0 4.2L74.5 8.4L74.1 12.6L73.6 16.8L72.9 21.0L71.9 25.2L70.6 29.2L68.9 33.2L67.0 37.0L64.9 40.8L62.6 44.4L60.3 48.1L57.8 51.6L55.1 55.1L52.1 58.3L48.9 61.3L45.4 63.9L41.7 66.3L37.8 68.4L33.9 70.4L29.9 72.2L25.8 73.7L21.6 75.1L17.4 76.1L13.0 76.6L8.7 76.8L4.3 76.6L-0.0 76.0L-4.2 75.2L-8.4 74.2L-12.4 73.0L-16.4 71.8L-20.3 70.5L-24.2 69.1L-28.0 67.6L-31.8 66.1L-35.6 64.4L-39.3 62.5L-42.9 60.4L-46.3 58.1L-49.6 55.5L-52.8 52.7L-55.7 49.8L-58.5 46.6L-61.1 43.4L-63.6 39.9L-65.8 36.4L-67.7 32.6L-69.4 28.7L-70.8 24.8L-72.1 20.8L-73.2 16.7L-74.4 12.6L-75.5 8.5L-76.5 4.3L-77.2 -0.0L-77.7 -4.4L-77.6 -8.7L-77.1 -13.1L-76.2 -17.4L-75.0 -21.6L-73.6 -25.7L-72.0 -29.8L-70.2 -33.8L-68.3 -37.8L-66.1 -41.5L-63.6 -45.1L-60.7 -48.4L-57.6 -51.5L-54.3 -54.3L-50.9 -57.0L-47.5 -59.5L-44.0 -62.0L-40.4 -64.3L-36.7 -66.4L-32.8 -68.2L-28.9 -69.7L-24.8 -70.9L-20.7 -71.9L-16.6 -72.8L-12.5 -73.6L-8.4 -74.3L-4.2 -74.9L0.0 -75.4L4.3 -75.7L8.5 -75.7L12.8 -75.4L17.1 -74.8L21.2 -73.7L25.3 -72.4L29.3 -70.7L33.1 -68.7L36.7 -66.4L40.2 -63.9L43.5 -61.3L46.7 -58.6L49.8 -55.7L52.8 -52.8L55.7 -49.7L58.4 -46.5L60.9 -43.2L63.3 -39.8L65.5 -36.2L67.6 -32.6L69.6 -28.8L71.4 -25.0L73.0 -21.0L74.3 -17.0L75.1 -12.8L75.5 -8.5L75.6 -4.2Z',
      ),
    ];

List<double> _numbers(String d) => RegExp(
  r'-?\d+(\.\d+)?',
).allMatches(d).map((m) => double.parse(m.group(0)!)).toList();

void main() {
  group('wavePath', () {
    for (final ref in _wave) {
      test('matches the board for ${ref.name}', () {
        final want = _numbers(ref.d);
        final got = ref.build(ref.phase);
        expect(got, hasLength(112));
        expect(want, hasLength(224));
        for (var j = 0; j < got.length; j++) {
          expect(got[j].dx, closeTo(want[2 * j], .06), reason: 'x of point $j');
          expect(
            got[j].dy,
            closeTo(want[2 * j + 1], .06),
            reason: 'y of point $j',
          );
        }
      });
    }

    test('is a closed path around the middle', () {
      final path = wavePath(0, base: 76, amp: 1, seed: 1.3);
      final box = path.getBounds();
      expect(box.center.dx.abs(), lessThan(2));
      expect(box.center.dy.abs(), lessThan(2));
      expect(box.width, closeTo(152, 8));
      expect(path.contains(Offset.zero), isTrue);
    });

    test('a bigger amp makes a wobblier ring', () {
      double spread(double amp) {
        final r = wavePoints(
          1,
          base: 76,
          amp: amp,
          seed: 1.3,
        ).map((p) => p.distance);
        return r.reduce(math.max) - r.reduce(math.min);
      }

      expect(spread(1.9), greaterThan(spread(.1) * 5));
    });
  });

  group('colours', () {
    test('o2 and o3 of #FF5A36 as the design mixes them in srgb', () {
      final p = OrbPalette.fromAccent(_orange);
      expect(p.o1, _orange);
      // 38% accent and 62% white.
      final o2 = _rgb(p.o2);
      expect(o2[0], closeTo(255, .01));
      expect(o2[1], closeTo(90 * .38 + 255 * .62, .01));
      expect(o2[2], closeTo(54 * .38 + 255 * .62, .01));
      // 50% accent and 50% #14082a.
      final o3 = _rgb(p.o3);
      expect(o3[0], closeTo((255 + 0x14) / 2, .01));
      expect(o3[1], closeTo((90 + 0x08) / 2, .01));
      expect(o3[2], closeTo((54 + 0x2a) / 2, .01));
    });

    // Reference: color-mix() painted by Chrome into a canvas, read back as 8
    // bit sRGB (so within a step or two of the exact value).
    const chrome = <int, List<List<int>>>{
      0xFFFF5A36: [
        [255, 192, 179],
        [138, 49, 48],
        [192, 128, 159],
        [255, 143, 65],
      ],
      0xFFB07CFF: [
        [225, 205, 255],
        [98, 66, 149],
        [143, 132, 255],
        [219, 161, 169],
      ],
      0xFFFF5E86: [
        [255, 194, 209],
        [137, 51, 88],
        [192, 126, 191],
        [255, 145, 106],
      ],
      0xFF3BE08A: [
        [181, 243, 211],
        [40, 116, 90],
        [71, 190, 198],
        [199, 200, 105],
      ],
    };
    for (final e in chrome.entries) {
      test('o2 o3 o4 b6 of #${e.key.toRadixString(16)} match the browser', () {
        final p = OrbPalette.fromAccent(Color(e.key));
        _expectRgb(p.o2, e.value[0]);
        _expectRgb(p.o3, e.value[1]);
        _expectRgb(p.o4, e.value[2]);
        _expectRgb(p.b6, e.value[3]);
      });
    }

    test('an oklab mix keeps its ends and puts grey half way in lightness', () {
      const a = Color(0xFF3FD6D3), b = Color(0xFFB07CFF);
      expect(mixOklab(a, 1, b).toARGB32(), a.toARGB32());
      expect(mixOklab(a, 0, b).toARGB32(), b.toARGB32());
      // Half of black and white in OKLab is L .5, which is sRGB 99.
      final grey = mixOklab(
        const Color(0xFFFFFFFF),
        .5,
        const Color(0xFF000000),
      );
      _expectRgb(grey, [99, 99, 99]);
      // Not the same as the srgb mix, which is 128.
      expect(
        _rgb(mixSrgb(const Color(0xFFFFFFFF), .5, const Color(0xFF000000)))[0],
        closeTo(127.5, .01),
      );
    });

    test('the raw accent is used as it is, never lightened', () {
      const dark = Color(0xFF1A237E);
      expect(OrbPalette.fromAccent(dark).o1, dark);
    });
  });

  group('the frame loop', () {
    test('listening: lv .12 to .22, k about .75 to .76', () {
      var lo = 1.0, hi = 0.0;
      _run(
        OrbLook.listen,
        3,
        each: (d) {
          if (d.time < 1) return;
          lo = math.min(lo, d.lv);
          hi = math.max(hi, d.lv);
          expect(d.k, inInclusiveRange(.752, .762));
        },
      );
      expect(lo, greaterThanOrEqualTo(.12));
      expect(hi, lessThanOrEqualTo(.22));
      expect(hi - lo, greaterThan(.03), reason: 'it breathes');
    });

    test('hearing with level 1 swells to about .97, quiet to about .85', () {
      expect(_run(OrbLook.hear, 3, level: 1).k, closeTo(.97, .01));
      expect(_run(OrbLook.hear, 3, level: 0).k, closeTo(.85, .01));
      final mid = _run(OrbLook.hear, 3, level: .5);
      expect(mid.k, closeTo(.78 + .2 * (.35 + .3), .01));
    });

    test('the level is read only while hearing', () {
      expect(_run(OrbLook.listen, 3, level: 1).k, lessThan(.77));
    });

    test('thinking is a little smaller than listening and low', () {
      _run(
        OrbLook.think,
        3,
        each: (d) {
          if (d.time < 1) return;
          expect(d.k, inInclusiveRange(.70, .74));
        },
      );
      expect(_run(OrbLook.think, 3).lv, closeTo(.18, .005));
    });

    test('speaking pulses between about .85 and .95', () {
      var lo = 1.0, hi = 0.0;
      _run(
        OrbLook.speak,
        6,
        each: (d) {
          if (d.time < 1) return;
          lo = math.min(lo, d.k);
          hi = math.max(hi, d.k);
        },
      );
      expect(lo, greaterThanOrEqualTo(.845));
      expect(hi, lessThanOrEqualTo(.955));
      expect(hi - lo, greaterThan(.04));
    });

    test('paused is .62 and still, mic off is .7', () {
      final p = _run(OrbLook.pause, 3);
      expect(p.k, closeTo(.62, 1e-9));
      expect(p.lv, closeTo(0, 1e-3));
      expect(_run(OrbLook.dim, 3).k, closeTo(.7, 1e-9));
    });

    test('lv eases by dt over 90 ms, as the design does', () {
      final d = OrbDynamics()..step(OrbLook.listen, 0);
      d.step(OrbLook.listen, 90);
      expect(d.lv, closeTo(orbTargets(OrbLook.listen, .09, 0).target, 1e-9));
      final slow = OrbDynamics()..step(OrbLook.listen, 0);
      slow.step(OrbLook.listen, 45);
      expect(
        slow.lv,
        closeTo(orbTargets(OrbLook.listen, .045, 0).target * .5, 1e-9),
      );
    });

    test('the targets are the design numbers', () {
      final l = orbTargets(OrbLook.listen, 0, 0);
      expect(l.target, closeTo(.12 + .1 * .5, 1e-9));
      expect(l.k, closeTo(.74 + .1 * l.target, 1e-9));
      final h = orbTargets(OrbLook.hear, 0, 1);
      expect(h.target, 0.95);
      expect(h.k, closeTo(.78 + .2 * .95, 1e-9));
      final s = orbTargets(OrbLook.speak, 1, 0);
      final w = math.sin(7.1).abs() * (.6 + .4 * math.sin(1.9 + 1));
      expect(s.target, closeTo(.3 + .65 * w, 1e-9));
      expect(s.k, closeTo(.8 + .16 * s.target, 1e-9));
      expect(orbTargets(OrbLook.think, 0, 0).target, .18);
      expect(orbTargets(OrbLook.pause, 3, 1).k, .62);
    });

    test('the ring: amplitude, phase speed and detail per look', () {
      final listen = _run(OrbLook.listen, 2);
      expect(listen.wPh, closeTo(2 * .5, .02));
      expect(listen.wAmp, closeTo(.5 + 1.0 * listen.lv, .15));
      expect(listen.wHf, closeTo(.9, .01));
      final think = _run(OrbLook.think, 2);
      expect(think.wPh, closeTo(2 * .9, .02));
      expect(think.wHf, closeTo(.3, .01));
      final pause = _run(OrbLook.pause, 2);
      expect(pause.wPh, closeTo(2 * .06, .01));
      expect(pause.wAmp, closeTo(.1, .01));
      // The amplitude target is capped at 1.9.
      final loud = _run(OrbLook.hear, 3, level: 1);
      expect(loud.wAmp, lessThanOrEqualTo(1.9));
      expect(loud.wAmp, closeTo(math.min(1.9, .7 + 1.8 * loud.lv), .1));
    });

    test('the detail eases over 400 ms, the amplitude over 90 ms', () {
      final d = _run(OrbLook.listen, 2);
      expect(d.wHf, closeTo(.9, .01));
      _run(OrbLook.think, .2, from: d);
      expect(d.wHf, inExclusiveRange(.3, .9));
    });

    test(
      'blobs run 4 s thinking or speaking, 6 s listening, else their own',
      () {
        expect(_run(OrbLook.speak, 3).blobPhase.first, closeTo(.75, .02));
        expect(_run(OrbLook.think, 2).blobPhase.last, closeTo(.5, .02));
        expect(_run(OrbLook.listen, 3).blobPhase[3], closeTo(.5, .02));
        // Paused keeps the base durations: b1 9 s, b4 8 s (index 4).
        final p = _run(OrbLook.pause, 4.5);
        expect(p.blobPhase[0], closeTo(.5, .02));
        expect(p.blobPhase[4], closeTo(4.5 / 8, .02));
      },
    );

    test('the aurora turns 3.2 s thinking, 7 s speaking, 11 s listening', () {
      expect(_run(OrbLook.think, 1.6).auroraTurn, closeTo(.5, .02));
      expect(_run(OrbLook.speak, 3.5).auroraTurn, closeTo(.5, .02));
      expect(_run(OrbLook.listen, 5.5).auroraTurn, closeTo(.5, .02));
      expect(_run(OrbLook.pause, 8).auroraTurn, closeTo(.5, .02));
      expect(orbAuroraOpacity(OrbLook.think), .85);
      expect(orbAuroraOpacity(OrbLook.speak), .7);
      expect(orbAuroraOpacity(OrbLook.listen), .5);
      expect(_run(OrbLook.think, 2).auroraOpacity, closeTo(.85, .01));
    });

    test('the core pulse: osk speaking, obr with the mic off', () {
      expect(orbSpeakPulse(0), closeTo(.95, 1e-9));
      expect(orbSpeakPulse(.35), closeTo(1.04, 1e-9));
      expect(orbSpeakPulse(.65), closeTo(.98, 1e-9));
      expect(orbSpeakPulse(.999), closeTo(.95, 1e-2));
      expect(orbBreath(0), closeTo(.97, 1e-9));
      expect(orbBreath(.5), closeTo(1.03, 1e-9));
      var lo = 2.0, hi = 0.0;
      _run(
        OrbLook.speak,
        3,
        each: (d) {
          if (d.time < .5) return;
          lo = math.min(lo, d.coreMul);
          hi = math.max(hi, d.coreMul);
        },
      );
      expect(lo, closeTo(.95, .01));
      expect(hi, closeTo(1.04, .01));
      final dim = _run(OrbLook.dim, 2.2);
      expect(dim.coreMul, closeTo(1.03, .01), reason: 'half of 4.4 s');
      expect(_run(OrbLook.listen, 2).coreMul, 1);
    });

    test('a change of look glides instead of jumping', () {
      final d = _run(OrbLook.listen, 2);
      final before = d.k;
      d.step(OrbLook.pause, 16);
      expect(d.k, closeTo(before, .02));
      expect(d.k, greaterThan(.7));
      _run(OrbLook.pause, 2, from: d);
      expect(d.k, closeTo(.62, .001));
    });

    test('reduced motion: still, k .8 (.62 paused, .7 mic off), lv .3', () {
      for (final look in OrbLook.values) {
        final d = OrbDynamics()..settle(look);
        final k = switch (look) {
          OrbLook.pause => .62,
          OrbLook.dim => .7,
          _ => .8,
        };
        expect(d.k, k, reason: '$look');
        expect(orbStillK(look), k);
        expect(d.lv, .3);
        expect(d.wPh, 0);
        expect(d.coreMul, 1);
        expect(d.blobPhase.every((p) => p == 0), isTrue);
        expect(d.auroraTurn, 0);
        expect(d.filter, orbFilterFor(look));
      }
    });
  });

  group('the blobs', () {
    test('six, in the markup order b1 b2 b3 b6 b4 b5', () {
      expect(orbBlobs, hasLength(6));
      expect(orbBlobs.map((b) => b.seconds), [9, 11, 13, 12, 8, 10]);
      expect(orbBlobs.map((b) => b.opacity), [.95, .9, .85, .7, .62, .42]);
      expect(orbBlobs.map((b) => b.color), [
        OrbBlobColor.o2,
        OrbBlobColor.o3,
        OrbBlobColor.o4,
        OrbBlobColor.b6,
        OrbBlobColor.white,
        OrbBlobColor.white,
      ]);
    });

    test('at rest at the ends of a cycle, fully moved half way', () {
      for (final b in orbBlobs) {
        final rest = b.pose(0);
        expect(rest.dx, 0);
        expect(rest.dy, 0);
        expect(rest.scale, 1);
        expect(rest.rot, closeTo(b.rot0 * math.pi / 180, 1e-9));
        final end = b.pose(1);
        expect(end.dx, closeTo(0, 1e-9));
        final mid = b.pose(.5);
        expect(mid.dx, closeTo(b.dx, 1e-9));
        expect(mid.dy, closeTo(b.dy, 1e-9));
        expect(mid.scale, closeTo(b.scale, 1e-9));
        expect(mid.rot, closeTo(b.rot1 * math.pi / 180, 1e-9));
        // Ease in and out: a quarter of the way there is less than a quarter.
        final q = b.pose(.125);
        expect(q.dx.abs(), lessThan(b.dx.abs() * .25));
      }
    });
  });

  group('the core filter', () {
    List<double> apply(List<double> m, List<double> rgb) => [
      for (var r = 0; r < 3; r++)
        m[r * 5] * rgb[0] + m[r * 5 + 1] * rgb[1] + m[r * 5 + 2] * rgb[2],
    ];

    test('listening, thinking and speaking are not filtered', () {
      for (final l in [
        OrbLook.listen,
        OrbLook.hear,
        OrbLook.think,
        OrbLook.speak,
      ]) {
        expect(orbFilterIsIdentity(orbFilterFor(l)), isTrue, reason: '$l');
      }
    });

    test('paused is saturate(.5) brightness(.7)', () {
      final m = orbFilterFor(OrbLook.pause);
      expect(m, hasLength(20));
      // Pure red: saturate(.5) gives (154.7, 27.2, 27.2), then x .7.
      final red = apply(m, [255, 0, 0]);
      expect(red[0], closeTo(255 * .6065 * .7, .01));
      expect(red[1], closeTo(255 * .1065 * .7, .01));
      expect(red[2], closeTo(255 * .1065 * .7, .01));
      // Alpha untouched.
      expect(m.sublist(15), [0, 0, 0, 1, 0]);
    });

    test('mic off is grayscale(1) brightness(.55)', () {
      final g = apply(orbFilterFor(OrbLook.dim), [255, 0, 0]);
      expect(g[0], closeTo(255 * .2126 * .55, .01));
      expect(g[1], g[0]);
      expect(g[2], g[0]);
    });
  });

  group('the accent glide', () {
    test('it passes through the colours between, then lands', () {
      final sim = OrbSim(_orange)..look = OrbLook.listen;
      sim.setAccent(_teal, glide: true);
      expect(sim.accent, _orange);
      sim.advance(550);
      final mid = _rgb(sim.accent);
      final a = _rgb(_orange), b = _rgb(_teal);
      for (var i = 0; i < 3; i++) {
        expect(
          mid[i],
          inInclusiveRange(math.min(a[i], b[i]), math.max(a[i], b[i])),
        );
      }
      expect(sim.accent, isNot(_orange));
      expect(sim.accent, isNot(_teal));
      sim.advance(550);
      expect(sim.accent, _teal);
      expect(sim.palette.o1, _teal);
    });

    test('it follows the CSS ease curve', () {
      final sim = OrbSim(const Color(0xFF000000))..look = OrbLook.listen;
      sim.setAccent(const Color(0xFFFFFFFF), glide: true);
      sim.advance(OrbSim.glideMs / 2);
      // ease (.25, .1, .25, 1) is past half way at half the time.
      expect(sim.accent.r, greaterThan(.6));
    });

    test('a new colour mid-glide starts from where the colour is', () {
      final sim = OrbSim(_orange)..look = OrbLook.listen;
      sim.setAccent(_teal, glide: true);
      sim.advance(500);
      final at = sim.accent;
      sim.setAccent(const Color(0xFFB07CFF), glide: true);
      expect(sim.accent, at);
    });

    test('without glide it is at once', () {
      final sim = OrbSim(_orange)..look = OrbLook.listen;
      sim.setAccent(_teal, glide: false);
      expect(sim.accent, _teal);
    });
  });

  group('the widget', () {
    testWidgets('draws every look without an exception', (tester) async {
      final looks = <Widget>[
        _orb(OrbPhase.paused),
        _orb(OrbPhase.paused, micOff: true),
        _orb(OrbPhase.listening),
        _orb(OrbPhase.listening, hearing: true, level: .9),
        _orb(OrbPhase.thinking),
        _orb(OrbPhase.speaking),
        _orb(OrbPhase.speaking, small: true, size: 24),
      ];
      for (final w in looks) {
        await tester.pumpWidget(w);
        await _frames(tester, 400);
        expect(tester.takeException(), isNull);
      }
      // And still, in each phase.
      for (final phase in OrbPhase.values) {
        await tester.pumpWidget(_orb(phase, reduceMotion: true));
        await tester.pump();
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('keeps the keys', (tester) async {
      await tester.pumpWidget(_orb(OrbPhase.listening));
      for (final key in [
        'voice-orb',
        'voice-orb-core',
        'voice-orb-halo',
        'voice-orb-ring',
      ]) {
        expect(find.byKey(Key(key)), findsOneWidget, reason: key);
      }
    });

    testWidgets('the tap target is the whole box', (tester) async {
      await tester.pumpWidget(_orb(OrbPhase.listening));
      expect(
        tester.getSize(find.byKey(const Key('voice-orb'))),
        const Size(250, 250),
      );
      await tester.pumpWidget(_orb(OrbPhase.listening, size: 24, small: true));
      expect(
        tester.getSize(find.byKey(const Key('voice-orb'))),
        const Size(24, 24),
      );
    });

    testWidgets('a tap reaches the callback', (tester) async {
      var taps = 0;
      await tester.pumpWidget(_orb(OrbPhase.speaking, onTap: () => taps++));
      await tester.tap(find.byKey(const Key('voice-orb')));
      expect(taps, 1);
      // Anywhere in the box, not only on the ball.
      final box = tester.getRect(find.byKey(const Key('voice-orb')));
      await tester.tapAt(box.topLeft + const Offset(4, 4));
      expect(taps, 2);
    });

    testWidgets('the state is read out by the screen reader', (tester) async {
      final handle = tester.ensureSemantics();
      final expected = {
        OrbPhase.paused: ('Paused', 'Tap to talk'),
        OrbPhase.listening: ('Listening', ''),
        OrbPhase.thinking: ('Thinking', 'Tap to interrupt'),
        OrbPhase.speaking: ('Speaking', 'Tap to interrupt'),
      };
      for (final e in expected.entries) {
        await tester.pumpWidget(_orb(e.key, onTap: () {}));
        final s = tester.getSemantics(find.byKey(const Key('voice-orb')));
        expect(s.label, e.value.$1);
        expect(s.hint, e.value.$2);
        expect(orbLabel(e.key), e.value.$1);
      }
      handle.dispose();
    });

    testWidgets('the look follows the phase, hearing and micOff', (
      tester,
    ) async {
      Future<OrbLook> look(Widget w) async {
        await tester.pumpWidget(w);
        return _sim(tester).look;
      }

      expect(await look(_orb(OrbPhase.paused)), OrbLook.pause);
      expect(await look(_orb(OrbPhase.paused, micOff: true)), OrbLook.dim);
      expect(await look(_orb(OrbPhase.listening)), OrbLook.listen);
      expect(await look(_orb(OrbPhase.listening, hearing: true)), OrbLook.hear);
      // hearing means nothing outside listening.
      expect(await look(_orb(OrbPhase.thinking, hearing: true)), OrbLook.think);
      expect(await look(_orb(OrbPhase.speaking, micOff: true)), OrbLook.speak);
    });

    testWidgets('the painters repaint on the ticker, not by rebuilding', (
      tester,
    ) async {
      await tester.pumpWidget(_orb(OrbPhase.listening));
      final painter = tester
          .widget<CustomPaint>(find.byKey(const Key('voice-orb-core')))
          .painter;
      final sim = _sim(tester);
      final wPh = sim.dyn.wPh;
      await _frames(tester, 500);
      expect(sim.dyn.wPh, greaterThan(wPh));
      expect(
        tester
            .widget<CustomPaint>(find.byKey(const Key('voice-orb-core')))
            .painter,
        same(painter),
      );
    });

    testWidgets('hearing swells with the real level', (tester) async {
      await tester.pumpWidget(
        _orb(OrbPhase.listening, hearing: true, level: 0),
      );
      await _frames(tester, 800);
      final quiet = _sim(tester).dyn.k;
      await tester.pumpWidget(
        _orb(OrbPhase.listening, hearing: true, level: 1),
      );
      await _frames(tester, 800);
      final loud = _sim(tester).dyn.k;
      expect(loud, greaterThan(quiet + .08));
      expect(loud, closeTo(.97, .02));
    });

    testWidgets('the accent glides over 1.1 s', (tester) async {
      await tester.pumpWidget(_orb(OrbPhase.listening, accent: _orange));
      await _frames(tester, 100);
      expect(_sim(tester).accent, _orange);
      await tester.pumpWidget(_orb(OrbPhase.listening, accent: _teal));
      await _frames(tester, 550);
      final mid = _sim(tester).accent;
      expect(mid, isNot(_orange));
      expect(mid, isNot(_teal));
      expect(mid.r, inInclusiveRange(_teal.r, _orange.r));
      expect(mid.g, inInclusiveRange(_orange.g, _teal.g));
      await _frames(tester, 600);
      expect(_sim(tester).accent, _teal);
      expect(_sim(tester).palette.o1, _teal);
    });

    testWidgets('the orb is not clipped to its box', (tester) async {
      await tester.pumpWidget(_orb(OrbPhase.listening));
      final stack = tester.widget<Stack>(
        find.descendant(
          of: find.byKey(const Key('voice-orb')),
          matching: find.byType(Stack),
        ),
      );
      expect(stack.clipBehavior, Clip.none);
    });
  });

  group('with motion', () {
    testWidgets('keeps moving in every phase, even paused', (tester) async {
      for (final phase in OrbPhase.values) {
        await tester.pumpWidget(_orb(phase));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.hasRunningAnimations, isTrue, reason: '$phase');
      }
    });

    testWidgets('paused still runs the blobs, but the ring is nearly still', (
      tester,
    ) async {
      await tester.pumpWidget(_orb(OrbPhase.paused));
      await _frames(tester, 200);
      final sim = _sim(tester);
      final blob = sim.dyn.blobPhase.first;
      final ring = sim.dyn.wPh;
      await _frames(tester, 2000);
      expect(sim.dyn.blobPhase.first, isNot(blob));
      expect(sim.dyn.wPh - ring, closeTo(2 * .06, .02));
      expect(sim.dyn.k, closeTo(.62, 1e-6));
    });

    testWidgets('a state change moves the numbers on, with no new orb', (
      tester,
    ) async {
      await tester.pumpWidget(_orb(OrbPhase.listening));
      await _frames(tester, 1000);
      final before = _sim(tester);
      await tester.pumpWidget(_orb(OrbPhase.speaking));
      await _frames(tester, 1000);
      expect(_sim(tester), same(before));
      expect(_sim(tester).look, OrbLook.speak);
    });

    testWidgets('leaving the screen stops the ticker cleanly', (tester) async {
      await tester.pumpWidget(_orb(OrbPhase.thinking));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
      expect(tester.hasRunningAnimations, isFalse);
    });
  });

  group('with Remove animations on', () {
    testWidgets('the orb is still: nothing keeps running', (tester) async {
      for (final phase in OrbPhase.values) {
        await tester.pumpWidget(_orb(phase, level: .8, reduceMotion: true));
        await tester.pumpAndSettle();
        expect(tester.hasRunningAnimations, isFalse, reason: '$phase');
      }
    });

    testWidgets('k .8, paused .62, mic off .7, level .3', (tester) async {
      final seen = <String, double>{};
      Future<void> take(String name, Widget w) async {
        await tester.pumpWidget(w);
        await tester.pumpAndSettle();
        final d = _sim(tester).dyn;
        seen[name] = d.k;
        expect(d.lv, .3, reason: name);
      }

      await take('listen', _orb(OrbPhase.listening, reduceMotion: true));
      await take('think', _orb(OrbPhase.thinking, reduceMotion: true));
      await take('speak', _orb(OrbPhase.speaking, reduceMotion: true));
      await take('pause', _orb(OrbPhase.paused, reduceMotion: true));
      await take(
        'dim',
        _orb(OrbPhase.paused, micOff: true, reduceMotion: true),
      );
      expect(seen, {
        'listen': .8,
        'think': .8,
        'speak': .8,
        'pause': .62,
        'dim': .7,
      });
    });

    testWidgets('the size does not follow the voice', (tester) async {
      await tester.pumpWidget(
        _orb(OrbPhase.listening, hearing: true, level: 0, reduceMotion: true),
      );
      final quiet = _sim(tester).dyn.k;
      await tester.pumpWidget(
        _orb(OrbPhase.listening, hearing: true, level: 1, reduceMotion: true),
      );
      await tester.pumpAndSettle();
      expect(_sim(tester).dyn.k, quiet);
    });

    testWidgets('the paused and mic-off filters still apply', (tester) async {
      await tester.pumpWidget(_orb(OrbPhase.paused, reduceMotion: true));
      expect(orbFilterIsIdentity(_sim(tester).dyn.filter), isFalse);
      await tester.pumpWidget(
        _orb(OrbPhase.paused, micOff: true, reduceMotion: true),
      );
      expect(_sim(tester).dyn.filter, orbFilterFor(OrbLook.dim));
      await tester.pumpWidget(_orb(OrbPhase.listening, reduceMotion: true));
      expect(orbFilterIsIdentity(_sim(tester).dyn.filter), isTrue);
    });

    testWidgets('a new accent is immediate, not a glide', (tester) async {
      await tester.pumpWidget(
        _orb(OrbPhase.listening, accent: _orange, reduceMotion: true),
      );
      await tester.pumpWidget(
        _orb(OrbPhase.listening, accent: _teal, reduceMotion: true),
      );
      expect(_sim(tester).accent, _teal);
    });

    testWidgets('turning motion back on starts the ticker again', (
      tester,
    ) async {
      await tester.pumpWidget(_orb(OrbPhase.listening, reduceMotion: true));
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
      await tester.pumpWidget(_orb(OrbPhase.listening));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpWidget(_orb(OrbPhase.listening, reduceMotion: true));
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
    });
  });
}
