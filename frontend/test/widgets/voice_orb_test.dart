import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/voice_orb.dart';

Widget _orb(
  OrbPhase phase, {
  double level = 0,
  bool reduceMotion = false,
  VoidCallback? onTap,
  Color accent = const Color(0xFFFF5A36),
}) => MaterialApp(
  theme: buildTempoTheme(),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
    child: child!,
  ),
  home: Scaffold(
    body: Center(
      child: VoiceOrb(phase: phase, level: level, accent: accent, onTap: onTap),
    ),
  ),
);

Color _core(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(
    find.descendant(
      of: find.byKey(const Key('voice-orb-core')),
      matching: find.byType(DecoratedBox),
    ),
  );
  final decoration = box.decoration as BoxDecoration;
  return (decoration.gradient! as RadialGradient).colors.first;
}

void main() {
  group('orbColor', () {
    const accent = Color(0xFF3FA9F5);

    test('every state has its own colour', () {
      final colours = {for (final p in OrbPhase.values) p: orbColor(p, accent)};
      expect(colours.values.toSet(), hasLength(OrbPhase.values.length));
    });

    test('a grey accent still gives four different colours', () {
      const grey = Color(0xFF9E9E9E);
      final colours = {for (final p in OrbPhase.values) orbColor(p, grey)};
      expect(colours, hasLength(OrbPhase.values.length));
    });

    test('listening is the accent itself', () {
      expect(orbColor(OrbPhase.listening, accent), accent);
    });

    test('paused is dimmer than listening', () {
      expect(
        orbColor(OrbPhase.paused, accent).computeLuminance(),
        lessThan(orbColor(OrbPhase.listening, accent).computeLuminance()),
      );
    });
  });

  group('with motion', () {
    testWidgets('keeps moving while it listens', (tester) async {
      await tester.pumpWidget(_orb(OrbPhase.listening));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.hasRunningAnimations, isTrue);
    });

    testWidgets('the louder the voice the bigger the orb', (tester) async {
      await tester.pumpWidget(_orb(OrbPhase.listening, level: 0));
      await tester.pump(const Duration(milliseconds: 600));
      final quiet = tester
          .getSize(find.byKey(const Key('voice-orb-core')))
          .width;
      await tester.pumpWidget(_orb(OrbPhase.listening, level: 1));
      await tester.pump(const Duration(milliseconds: 600));
      final loud = tester
          .getSize(find.byKey(const Key('voice-orb-core')))
          .width;
      expect(loud, greaterThan(quiet));
    });
  });

  group('with Remove animations on', () {
    testWidgets('the orb is still: nothing keeps running', (tester) async {
      await tester.pumpWidget(
        _orb(OrbPhase.listening, level: 0.8, reduceMotion: true),
      );
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('the size does not follow the voice', (tester) async {
      await tester.pumpWidget(
        _orb(OrbPhase.listening, level: 0, reduceMotion: true),
      );
      final quiet = tester.getSize(find.byKey(const Key('voice-orb-core')));
      await tester.pumpWidget(
        _orb(OrbPhase.listening, level: 1, reduceMotion: true),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byKey(const Key('voice-orb-core'))), quiet);
    });

    testWidgets('the colour still tells the state', (tester) async {
      final seen = <Color>[];
      for (final phase in OrbPhase.values) {
        await tester.pumpWidget(_orb(phase, reduceMotion: true));
        await tester.pumpAndSettle();
        seen.add(_core(tester));
      }
      expect(seen.toSet(), hasLength(OrbPhase.values.length));
    });

    testWidgets('a change of state is immediate, not a glide', (tester) async {
      await tester.pumpWidget(_orb(OrbPhase.paused, reduceMotion: true));
      await tester.pumpWidget(_orb(OrbPhase.speaking, reduceMotion: true));
      await tester.pump();
      expect(
        _core(tester),
        orbColor(OrbPhase.speaking, const Color(0xFFFF5A36)),
      );
    });
  });

  testWidgets('a tap reaches the callback', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_orb(OrbPhase.speaking, onTap: () => taps++));
    await tester.tap(find.byKey(const Key('voice-orb')));
    expect(taps, 1);
  });

  testWidgets('the state is read out by the screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_orb(OrbPhase.thinking, onTap: () {}));
    expect(find.bySemanticsLabel('Thinking'), findsOneWidget);
    await tester.pumpWidget(_orb(OrbPhase.paused, onTap: () {}));
    expect(find.bySemanticsLabel('Paused'), findsOneWidget);
    handle.dispose();
  });
}
