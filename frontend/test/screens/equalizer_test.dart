import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:frontend/src/widgets/equalizer.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/screen_harness.dart';

/// S11 Equalizer: a sheet with the on/off switch, preset chips, the gains
/// drawn as a curve you can drag, and a reset. The stored state and the
/// audio effect are the ones the sheet already used.
const _c = TempoTokens.colors;
const _z = TempoTokens.size;

Future<FakeHandler> _open(
  WidgetTester tester, {
  Map<String, Object> prefs = const {},
  double width = 360,
  double height = 800,
  double textScale = 1.0,
  FakeHandler? handler,
  bool settle = true,
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  setPhone(tester, width: width, height: height, textScale: textScale);
  final h = handler ?? FakeHandler();
  await tester.pumpWidget(
    host(
      const Align(alignment: Alignment.bottomCenter, child: EqualizerSheet()),
      handler: h,
    ),
  );
  if (settle) await settleScreen(tester);
  return h;
}

Future<SharedPreferences> _stored(WidgetTester tester) async =>
    (await tester.runAsync(SharedPreferences.getInstance))!;

Finder _zone(int band) => find.byKey(Key('eq-band-$band'));

/// Drags the point of [band] to [dy] below the middle of the curve.
Future<void> _setBand(
  WidgetTester tester,
  int band,
  double dyFromMiddle,
) async {
  final curve = tester.getRect(find.byKey(const Key('eq-curve')));
  final zone = tester.getRect(_zone(band));
  final target = Offset(zone.center.dx, curve.center.dy + dyFromMiddle);
  final gesture = await tester.startGesture(
    Offset(zone.center.dx, curve.center.dy),
  );
  await gesture.moveTo(target);
  await gesture.up();
  await tester.pump();
}

void main() {
  setUpAll(loadBundledFonts);

  group('the sheet', () {
    testWidgets('has the surface colour, a 28 dp top and a 36 x 4 handle', (
      tester,
    ) async {
      await _open(tester);
      final deco =
          tester
                  .widget<DecoratedBox>(find.byKey(const Key('eq-sheet')))
                  .decoration
              as BoxDecoration;
      expect(deco.color, _c.surface1);
      expect(deco.borderRadius, TempoTokens.radius.sheetTop);
      expect(
        tester.getSize(find.byKey(const Key('sheet-handle'))),
        const Size(36, 4),
      );
    });

    testWidgets('has a title and an off switch to begin with', (tester) async {
      await _open(tester);
      expect(find.text('Equalizer'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    });

    testWidgets('shows a spinner until the saved state is loaded', (
      tester,
    ) async {
      await _open(tester, settle: false);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await settleScreen(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });
  });

  group('presets', () {
    testWidgets('every preset is a chip, Flat is selected first', (
      tester,
    ) async {
      await _open(tester);
      for (final name in [
        'Flat',
        'Bass Boost',
        'Treble Boost',
        'Rock',
        'Pop',
        'Jazz',
        'Classical',
        'Hip Hop',
        'R&B',
        'Electronic',
        'Vocal',
      ]) {
        expect(
          find.widgetWithText(TempoChip, name),
          findsOneWidget,
          reason: name,
        );
      }
      expect(
        tester
            .widget<TempoChip>(find.widgetWithText(TempoChip, 'Flat'))
            .selected,
        isTrue,
      );
    });

    testWidgets('the saved preset is the selected chip', (tester) async {
      await _open(tester, prefs: {'eq_preset': 'Flat'});
      expect(
        tester
            .widget<TempoChip>(find.widgetWithText(TempoChip, 'Flat'))
            .selected,
        isTrue,
      );
    });

    testWidgets('choosing one moves the gains, the audio and the saved state', (
      tester,
    ) async {
      final h = await _open(tester);
      await tester.tap(find.widgetWithText(TempoChip, 'Bass Boost'));
      await tester.pump();
      expect(
        [for (var i = 0; i < 5; i++) _gainLabel(tester, i)],
        ['+6', '+4', '0', '0', '0'],
      );
      expect(h.fakeEqualizer.params.gains, [6, 4, 0, 0, 0]);
      expect(find.text('Bass Boost · 5 bands'), findsOneWidget);
      final prefs = await _stored(tester);
      expect(prefs.getString('eq_preset'), 'Bass Boost');
      expect(prefs.getStringList('eq_gains'), [
        '6.0',
        '4.0',
        '0.0',
        '0.0',
        '0.0',
      ]);
    });
  });

  group('the curve', () {
    testWidgets('sits on a 28 dp card, 220 dp tall', (tester) async {
      await _open(tester);
      final card = tester.widget<DecoratedBox>(
        find.byKey(const Key('eq-curve-card')),
      );
      final deco = card.decoration as BoxDecoration;
      expect(deco.color, _c.surface2);
      expect(deco.borderRadius, TempoTokens.radius.heroAll);
      expect(
        tester.getSize(find.byKey(const Key('eq-curve'))).height,
        _z.eqCurveHeight,
      );
    });

    testWidgets('is drawn in the accent when on, muted when off', (
      tester,
    ) async {
      await _open(tester);
      EqCurvePainter painter() =>
          tester.widget<CustomPaint>(find.byKey(const Key('eq-curve'))).painter!
              as EqCurvePainter;
      expect(painter().enabled, isFalse);
      expect(painter().color, _c.textTertiary);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(painter().enabled, isTrue);
      // The fallback accent: no song is playing.
      expect(painter().color.toARGB32(), 0xFFFF5A36);
    });

    testWidgets('names each band by frequency, with its gain above', (
      tester,
    ) async {
      await _open(tester);
      for (final hz in ['60 Hz', '230 Hz', '910 Hz', '3.6k Hz', '14k Hz']) {
        expect(find.text(hz), findsOneWidget, reason: hz);
      }
      expect(
        [for (var i = 0; i < 5; i++) _gainLabel(tester, i)],
        ['0', '0', '0', '0', '0'],
      );
    });

    testWidgets('dragging a point up raises that band and calls it Custom', (
      tester,
    ) async {
      final h = await _open(tester);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      await _setBand(tester, 2, -60);
      final gain = h.fakeEqualizer.params.gains[2];
      expect(gain, greaterThan(3));
      expect(gain, lessThanOrEqualTo(15));
      expect(find.text('Custom · 5 bands'), findsOneWidget);
      final prefs = await _stored(tester);
      expect(prefs.getString('eq_preset'), 'Custom');
      expect(
        double.parse(prefs.getStringList('eq_gains')![2]),
        closeTo(gain, 0.01),
      );
    });

    testWidgets('dragging down lowers it, never past -15 dB', (tester) async {
      final h = await _open(tester);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      await _setBand(tester, 0, 400);
      expect(h.fakeEqualizer.params.gains[0], -15);
    });

    testWidgets('tapping a point sets it too', (tester) async {
      final h = await _open(tester);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      final curve = tester.getRect(find.byKey(const Key('eq-curve')));
      await tester.tapAt(
        Offset(tester.getCenter(_zone(4)).dx, curve.center.dy - 50),
      );
      await tester.pump();
      expect(h.fakeEqualizer.params.gains[4], greaterThan(0));
    });

    testWidgets('does nothing while the equalizer is off', (tester) async {
      final h = await _open(tester);
      await _setBand(tester, 1, -60);
      expect(h.fakeEqualizer.params.gains, everyElement(0));
      expect(find.text('Flat · 5 bands'), findsOneWidget);
    });

    testWidgets('a screen reader can raise and lower a band', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await _open(tester, prefs: {'eq_enabled': true});
      final node = tester.getSemantics(_zone(1));
      expect(node.label, contains('230 Hz'));
      final data = node.getSemanticsData();
      expect(data.hasAction(SemanticsAction.increase), isTrue);
      expect(data.hasAction(SemanticsAction.decrease), isTrue);
      tester.semantics.performAction(
        find.semantics.byLabel(RegExp('230 Hz')),
        SemanticsAction.increase,
      );
      await tester.pump();
      expect(h.fakeEqualizer.params.gains[1], 1);
      handle.dispose();
    });
  });

  group('on and off', () {
    testWidgets('the switch turns the effect on and saves it', (tester) async {
      final h = await _open(tester);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(h.fakeEqualizer.enabledValue, isTrue);
      expect((await _stored(tester)).getBool('eq_enabled'), isTrue);
    });

    testWidgets('saved state comes back: on, Rock and its gains', (
      tester,
    ) async {
      final h = await _open(
        tester,
        prefs: {
          'eq_enabled': true,
          'eq_preset': 'Rock',
          'eq_gains': ['5.0', '3.0', '-1.0', '3.0', '5.0'],
        },
      );
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      expect(
        [for (var i = 0; i < 5; i++) _gainLabel(tester, i)],
        ['+5', '+3', '-1', '+3', '+5'],
      );
      expect(h.fakeEqualizer.enabledCalls, [true]);
      expect(h.fakeEqualizer.params.gains, [5, 3, -1, 3, 5]);
      expect(find.text('Rock · 5 bands'), findsOneWidget);
    });

    testWidgets('a damaged gain list falls back to the preset', (tester) async {
      await _open(
        tester,
        prefs: {
          'eq_preset': 'Rock',
          'eq_gains': ['x', '1'],
        },
      );
      expect(
        [for (var i = 0; i < 5; i++) _gainLabel(tester, i)],
        ['+5', '+3', '-1', '+3', '+5'],
      );
    });

    testWidgets('Reset to flat flattens the curve and says so', (tester) async {
      final h = await _open(
        tester,
        prefs: {
          'eq_enabled': true,
          'eq_preset': 'Rock',
          'eq_gains': ['5.0', '3.0', '-1.0', '3.0', '5.0'],
        },
      );
      await tester.tap(find.text('Reset to flat'));
      await tester.pump();
      expect(h.fakeEqualizer.params.gains, everyElement(0));
      expect(find.text('Flat · 5 bands'), findsOneWidget);
      expect((await _stored(tester)).getString('eq_preset'), 'Flat');
    });

    testWidgets('with no audio session yet it still opens, after 3 s', (
      tester,
    ) async {
      final handler = FakeHandler();
      handler.fakeEqualizer.parametersFuture =
          Completer<AndroidEqualizerParameters>().future;
      await _open(tester, handler: handler, settle: false);
      await tester.pump(const Duration(seconds: 4));
      await settleScreen(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byKey(const Key('eq-curve')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('text, small screens', () {
    for (final scale in [1.0, 1.3]) {
      for (final w in [360.0, 320.0]) {
        testWidgets('${w.toInt()} dp at ${scale}x does not overflow', (
          tester,
        ) async {
          await _open(
            tester,
            width: w,
            height: 568,
            textScale: scale,
            prefs: {
              'eq_enabled': true,
              'eq_preset': 'Rock',
              'eq_gains': ['15.0', '-15.0', '-1.0', '12.0', '-12.0'],
            },
          );
          expect(tester.takeException(), isNull);
          expect(find.byKey(const Key('eq-curve')), findsOneWidget);
        });
      }
    }

    testWidgets('every control is at least 48 dp', (tester) async {
      await _open(tester);
      expect(
        tester.getSize(find.byType(Switch)).height,
        greaterThanOrEqualTo(_z.minTouch),
      );
      expect(tester.getSize(_zone(0)).width, greaterThanOrEqualTo(_z.minTouch));
      expect(
        tester.getSize(find.widgetWithText(TextButton, 'Reset to flat')).height,
        greaterThanOrEqualTo(_z.minTouch),
      );
    });
  });
}

/// The gain written above a band, e.g. "+6".
String _gainLabel(WidgetTester tester, int band) => tester
    .widget<Text>(
      find.descendant(
        of: find.byKey(Key('eq-band-$band')),
        matching: find.byKey(Key('eq-gain-$band')),
      ),
    )
    .data!;
