import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/assistant_orb.dart';
import 'package:tempo/src/views/assistant/assistant_orb_look.dart';
import 'package:tempo/src/views/assistant/assistant_orb_motion.dart';
import 'package:tempo/src/views/assistant/assistant_orb_painter.dart';

const _red = Color(0xFFFF5A36);
const _gold = Color(0xFFE8B04A);
const _blue = Color(0xFF3FA9F5);
const _page = Color(0xFF121216);

// A theme is built once per accent and motion setting. The theme holds
// closures, so two builds of the same theme are never equal and MaterialApp
// would run a 200 ms theme animation (a ticker of its own) at every
// pumpWidget; the ticker counts below are for the orb only.
final _themes = <(Color, bool), ThemeData>{};

Widget _host(
  Widget child, {
  bool reduceMotion = false,
  bool motion = true,
  Color accent = _red,
}) => MaterialApp(
  theme: _themes[(accent, motion)] ??= buildTempoTheme(
    accent: accent,
    motion: motion,
  ),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
    child: child!,
  ),
  home: Scaffold(body: Center(child: child)),
);

OrbFrame _frame(WidgetTester tester) {
  final paint = tester.widget<CustomPaint>(
    find.descendant(
      of: find.byType(AssistantOrb),
      matching: find.byType(CustomPaint),
    ),
  );
  return (paint.painter! as AssistantOrbPainter).frame;
}

final _shotTheme = buildTempoTheme(accent: _red);

/// The pixels of the orb drawn on the page colour, 3x so the details show.
/// The page is [box] logical px square in the top left of the test screen, so
/// the orb is at (box / 2, box / 2).
Future<_Pixels> _draw(
  WidgetTester tester,
  AssistantOrb orb, {
  double box = 200,
}) async {
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: const MediaQueryData(),
        child: Theme(
          data: _shotTheme,
          // The test screen forces its child to fill it; Align lets the page
          // keep its own size.
          child: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: const Key('shot'),
              child: ColoredBox(
                color: _page,
                child: SizedBox(
                  width: box,
                  height: box,
                  child: Center(child: orb),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const Key('shot')),
  );
  late ui.Image image;
  late ByteData bytes;
  await tester.runAsync(() async {
    image = await boundary.toImage(pixelRatio: 3);
    bytes = (await image.toByteData())!;
  });
  return _Pixels(image.width, image.height, bytes);
}

class _Pixels {
  _Pixels(this.width, this.height, this._data);

  final int width;
  final int height;
  final ByteData _data;

  /// The colour at a point given in logical px of the capture.
  Color at(double x, double y) {
    final px = (x * 3).round().clamp(0, width - 1);
    final py = (y * 3).round().clamp(0, height - 1);
    final i = (py * width + px) * 4;
    return Color.fromARGB(
      _data.getUint8(i + 3),
      _data.getUint8(i),
      _data.getUint8(i + 1),
      _data.getUint8(i + 2),
    );
  }
}

int _spread(Color c) {
  final v = [c.r, c.g, c.b].map((x) => (x * 255).round()).toList()..sort();
  return v.last - v.first;
}

void main() {
  group('colours', () {
    test('the second colour is the accent mixed with white', () {
      final o = OrbColors.of(_red);
      expect(o.o2.computeLuminance(), greaterThan(_red.computeLuminance()));
      expect(o.o2.r, closeTo(_red.r * 0.38 + 0.62, 0.01));
    });

    test('the third colour is deeper than the accent', () {
      expect(
        OrbColors.of(_red).o3.computeLuminance(),
        lessThan(_red.computeLuminance()),
      );
    });

    test('mixing a colour with itself changes nothing', () {
      final same = orbMixOklab(_gold, _gold, 0.4);
      expect(same.r, closeTo(_gold.r, 0.01));
      expect(same.g, closeTo(_gold.g, 0.01));
      expect(same.b, closeTo(_gold.b, 0.01));
    });

    test('the blue-ish colour leans towards blue', () {
      final o = OrbColors.of(_red);
      expect(o.o4.b, greaterThan(_red.b));
    });

    test('the dim grey has no colour and is darker', () {
      final grey = orbGrey(_red);
      expect(grey.r, closeTo(grey.g, 0.001));
      expect(grey.g, closeTo(grey.b, 0.001));
      expect(grey.computeLuminance(), lessThan(_red.computeLuminance()));
    });
  });

  group('the ring', () {
    test('it closes after 112 points and stays near its radius', () {
      final points = orbWavePoints(phase: 5.9, base: 76, amp: 0.5, seed: 1.9);
      expect(points, hasLength(112));
      for (final p in points) {
        expect(p.distance, inInclusiveRange(70, 82));
      }
    });

    test('a stronger wave wobbles more', () {
      double spread(double amp) {
        final d = orbWavePoints(
          phase: 5.9,
          base: 76,
          amp: amp,
          seed: 1.9,
        ).map((p) => p.distance);
        return d.reduce((a, b) => a > b ? a : b) -
            d.reduce((a, b) => a < b ? a : b);
      }

      expect(spread(2.8), greaterThan(spread(0.5)));
    });
  });

  group('layout', () {
    for (final size in [12.0, 20, 24, 34, 42, 80, 104, 120]) {
      for (final mood in AssistantOrbMood.values) {
        testWidgets('${mood.name} at $size draws at exactly that size', (
          tester,
        ) async {
          await tester.pumpWidget(
            _host(AssistantOrb(size: size.toDouble(), mood: mood)),
          );
          await tester.pump(const Duration(milliseconds: 250));
          expect(tester.takeException(), isNull);
          expect(
            tester.getSize(find.byType(AssistantOrb)),
            Size.square(size.toDouble()),
          );
        });
      }
    }

    testWidgets('the glow does not push the neighbours', (tester) async {
      await tester.pumpWidget(
        _host(
          const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(width: 10, height: 10, key: Key('left')),
              AssistantOrb(size: 34, mood: AssistantOrbMood.listening),
              SizedBox(width: 10, height: 10, key: Key('right')),
            ],
          ),
        ),
      );
      final left = tester.getTopRight(find.byKey(const Key('left')));
      final orb = tester.getTopLeft(find.byType(AssistantOrb));
      final right = tester.getTopLeft(find.byKey(const Key('right')));
      expect(orb.dx, left.dx);
      expect(right.dx - orb.dx, 34);
    });

    testWidgets('it is left out of the accessibility tree', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _host(const AssistantOrb(size: 34), reduceMotion: true),
      );
      expect(
        find.descendant(
          of: find.byType(AssistantOrb),
          matching: find.byType(ExcludeSemantics),
        ),
        findsWidgets,
      );
      expect(find.bySemanticsLabel(RegExp('.')), findsNothing);
      handle.dispose();
    });

    testWidgets('a change of mood or level never changes its size', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(const AssistantOrb(size: 42, mood: AssistantOrbMood.idle)),
      );
      final before = tester.getSize(find.byType(AssistantOrb));
      await tester.pumpWidget(
        _host(
          const AssistantOrb(
            size: 42,
            mood: AssistantOrbMood.listening,
            level: 1,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.getSize(find.byType(AssistantOrb)), before);
    });
  });

  group('with motion', () {
    testWidgets('a live orb keeps moving', (tester) async {
      await tester.pumpWidget(_host(const AssistantOrb(size: 34)));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.hasRunningAnimations, isTrue);
    });

    testWidgets('it uses one ticker, however many moods it passes', (
      tester,
    ) async {
      for (final mood in AssistantOrbMood.values) {
        await tester.pumpWidget(_host(AssistantOrb(size: 34, mood: mood)));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.binding.transientCallbackCount, 1);
      }
    });

    testWidgets('thinking turns faster than idle', (tester) async {
      await tester.pumpWidget(
        _host(const AssistantOrb(size: 34, mood: AssistantOrbMood.thinking)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      final thinking = _frame(tester);
      final a0 = thinking.aurora;
      await tester.pump(const Duration(seconds: 1));
      final thinkingTurn = thinking.aurora - a0;

      await tester.pumpWidget(
        _host(const AssistantOrb(size: 34, key: Key('idle'))),
      );
      await tester.pump(const Duration(milliseconds: 100));
      final idle = _frame(tester);
      final b0 = idle.aurora;
      await tester.pump(const Duration(seconds: 1));
      final idleTurn = idle.aurora - b0;
      expect(thinkingTurn, greaterThan(idleTurn * 3));
    });

    testWidgets('the louder the voice the bigger the orb', (tester) async {
      await tester.pumpWidget(
        _host(
          const AssistantOrb(
            size: 42,
            mood: AssistantOrbMood.listening,
            level: 0,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      final quiet = _frame(tester).swell;
      await tester.pumpWidget(
        _host(
          const AssistantOrb(
            size: 42,
            mood: AssistantOrbMood.listening,
            level: 1,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(_frame(tester).swell, greaterThan(quiet + 0.1));
    });

    testWidgets('the voice only swells it while listening', (tester) async {
      await tester.pumpWidget(_host(const AssistantOrb(size: 42, level: 1)));
      await tester.pump(const Duration(milliseconds: 600));
      expect(_frame(tester).swell, 0);
    });

    testWidgets('it stops when its screen is covered and starts again', (
      tester,
    ) async {
      Widget orb({required bool enabled}) => _host(
        TickerMode(enabled: enabled, child: const AssistantOrb(size: 34)),
      );
      await tester.pumpWidget(orb(enabled: false));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.hasRunningAnimations, isFalse);
      await tester.pumpWidget(orb(enabled: true));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.hasRunningAnimations, isTrue);
    });
  });

  group('still', () {
    testWidgets('a still orb runs no ticker', (tester) async {
      await tester.pumpWidget(_host(const AssistantOrb(size: 20, still: true)));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.hasRunningAnimations, isFalse);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('Remove animations leaves every mood without a ticker', (
      tester,
    ) async {
      for (final mood in AssistantOrbMood.values) {
        await tester.pumpWidget(
          _host(
            AssistantOrb(size: 34, mood: mood, level: 0.8),
            reduceMotion: true,
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.hasRunningAnimations, isFalse, reason: mood.name);
      }
    });

    testWidgets('Motion off in Appearance leaves it without a ticker', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(const AssistantOrb(size: 34), motion: false),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('the still frame ignores the voice', (tester) async {
      await tester.pumpWidget(
        _host(
          const AssistantOrb(
            size: 42,
            mood: AssistantOrbMood.listening,
            level: 1,
            still: true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(_frame(tester).swell, 0);
    });

    testWidgets('turning motion off mid-way stops the ticker', (tester) async {
      await tester.pumpWidget(_host(const AssistantOrb(size: 34)));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpWidget(
        _host(const AssistantOrb(size: 34), reduceMotion: true),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.hasRunningAnimations, isFalse);
    });
  });

  group('the accent', () {
    testWidgets('it follows the cover accent when none is given', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(const AssistantOrb(size: 34), accent: _gold),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(_frame(tester).accent, _gold);
    });

    testWidgets('a new accent glides over 1.1 s and settles', (tester) async {
      await tester.pumpWidget(
        _host(const AssistantOrb(size: 34, accent: _red)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(_frame(tester).accent, _red);

      await tester.pumpWidget(
        _host(const AssistantOrb(size: 34, accent: _gold)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 400));
      final mid = _frame(tester).accent;
      expect(mid, isNot(_red));
      expect(mid, isNot(_gold));
      // Between the two, not past either.
      expect(mid.g, inInclusiveRange(_red.g, _gold.g));

      await tester.pump(const Duration(milliseconds: 1200));
      expect(_frame(tester).accent, _gold);
    });

    testWidgets('a still orb jumps to the new accent', (tester) async {
      await tester.pumpWidget(
        _host(const AssistantOrb(size: 34, accent: _red, still: true)),
      );
      await tester.pumpWidget(
        _host(const AssistantOrb(size: 34, accent: _gold, still: true)),
      );
      expect(_frame(tester).accent, _gold);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('the cover accent glides too', (tester) async {
      await tester.pumpWidget(
        _host(const AssistantOrb(size: 34), accent: _red),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(
        _host(const AssistantOrb(size: 34), accent: _blue),
      );
      // The theme itself settles in 200 ms; the orb's own glide starts after.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 500));
      final mid = _frame(tester).accent;
      expect(mid, isNot(_red));
      expect(mid, isNot(_blue));
      await tester.pump(const Duration(milliseconds: 1500));
      expect(_frame(tester).accent, _blue);
    });
  });

  group('in a list', () {
    Widget list() => _host(
      SizedBox(
        height: 400,
        child: ListView(
          scrollCacheExtent: const ScrollCacheExtent.pixels(4000),
          itemExtent: 80,
          children: [
            for (var i = 0; i < 40; i++)
              const Center(child: AssistantOrb(size: 34)),
          ],
        ),
      ),
    );

    testWidgets('only the orbs that can be seen animate', (tester) async {
      await tester.pumpWidget(list());
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      // 400 px of list at 80 px a row shows 5 or 6 rows; about 40 are built.
      expect(
        find.byType(AssistantOrb, skipOffstage: false).evaluate().length,
        greaterThan(20),
      );
      expect(tester.binding.transientCallbackCount, inInclusiveRange(4, 8));
    });

    testWidgets('scrolling hands the ticker to the orbs now in view', (
      tester,
    ) async {
      await tester.pumpWidget(list());
      await tester.pump(const Duration(milliseconds: 100));
      await tester.drag(find.byType(ListView), const Offset(0, -2400));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.binding.transientCallbackCount, inInclusiveRange(4, 8));

      await tester.drag(find.byType(ListView), const Offset(0, 2400));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.binding.transientCallbackCount, inInclusiveRange(4, 8));
    });
  });

  group('what it draws', () {
    testWidgets('a lit orb in the middle and the page around it', (
      tester,
    ) async {
      final px = await _draw(
        tester,
        const AssistantOrb(size: 80, still: true, accent: _red),
      );
      final centre = px.at(100, 100);
      final corner = px.at(4, 4);
      expect(corner, _page);
      expect(centre, isNot(_page));
      expect(centre.computeLuminance(), greaterThan(0.2));
    });

    testWidgets('it is tinted by the accent', (tester) async {
      // How much redder than blue the core is, over a grid across the orb.
      double warmth(_Pixels px) {
        var sum = 0.0;
        var n = 0;
        for (var x = 84.0; x <= 116; x += 8) {
          for (var y = 84.0; y <= 116; y += 8) {
            final c = px.at(x, y);
            sum += c.r - c.b;
            n++;
          }
        }
        return sum / n;
      }

      final warm = await _draw(
        tester,
        const AssistantOrb(size: 80, still: true, accent: _red),
      );
      final cool = await _draw(
        tester,
        const AssistantOrb(size: 80, still: true, accent: _blue),
      );
      expect(warmth(warm), greaterThan(warmth(cool) + 0.2));
    });

    testWidgets('the dim orb is grey, darker, with a faint halo', (
      tester,
    ) async {
      final live = await _draw(
        tester,
        const AssistantOrb(size: 80, still: true),
      );
      final dim = await _draw(
        tester,
        const AssistantOrb(size: 80, still: true, mood: AssistantOrbMood.dim),
      );
      for (final p in [
        const Offset(100, 100),
        const Offset(90, 112),
        const Offset(112, 90),
      ]) {
        expect(_spread(dim.at(p.dx, p.dy)), lessThan(14));
        expect(
          dim.at(p.dx, p.dy).computeLuminance(),
          lessThan(live.at(p.dx, p.dy).computeLuminance()),
        );
      }
    });

    testWidgets('a 12 px orb still shows a lit core', (tester) async {
      final px = await _draw(
        tester,
        const AssistantOrb(size: 12, still: true),
        box: 40,
      );
      expect(px.at(20, 20), isNot(_page));
      expect(px.at(2, 2), _page);
    });
  });
}
