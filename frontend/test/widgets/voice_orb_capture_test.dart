import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/voice_orb.dart';
import 'package:tempo/src/views/assistant/voice_orb_painter.dart';

/// Writes PNGs of the orb in each look. Skipped (it only pumps) unless
/// TEMPO_CAPTURE_DIR is set, because pixels differ by platform and are not
/// compared in CI:
///   TEMPO_CAPTURE_DIR=/some/dir flutter test test/widgets/voice_orb_capture_test.dart
///
/// Two sets: the live orb pumped for a few seconds in each phase, and
/// "static" frames that paint the painters directly with the numbers of the
/// design board's mock-ups (V1 to V4, V7), blobs at rest, to compare against
/// the board side by side.
final _dir = Platform.environment['TEMPO_CAPTURE_DIR'];

const _bg = Color(0xFF0B0B0F);
const _stage = 420.0;
const _violet = Color(0xFFB07CFF);
const _pink = Color(0xFFFF5E86);
const _orange = Color(0xFFFF5A36);

class _Shot {
  _Shot(this.name, this.orb) : key = GlobalKey();
  final String name;
  final Widget orb;
  final GlobalKey key;
}

final _sheetKey = GlobalKey();

Widget _sheet(List<_Shot> shots) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildTempoTheme(),
  home: Align(
    alignment: Alignment.topLeft,
    child: RepaintBoundary(
      key: _sheetKey,
      child: SizedBox(
        width: _stage * 4,
        height: _stage * 2,
        child: Wrap(
          children: [
            for (final s in shots)
              RepaintBoundary(
                key: s.key,
                child: SizedBox(
                  width: _stage,
                  height: _stage,
                  child: ColoredBox(
                    color: _bg,
                    child: Center(child: s.orb),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  ),
);

Future<void> _write(WidgetTester tester, GlobalKey key, String file) async {
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_dir!).create(recursive: true);
    await File('$_dir/$file').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

/// An orb painted from fixed numbers: the board's mock-up of a look.
Widget _frozen(
  OrbLook look, {
  required Color accent,
  required double k,
  required double lv,
  required double amp,
  required double hf,
  double size = 250,
  bool small = false,
}) {
  final sim = OrbSim(accent)
    ..look = look
    ..small = small;
  sim.dyn
    ..k = k
    ..lv = lv
    ..wAmp = amp
    ..wHf = hf
    // The board's mock-ups sit at 0% of the core animation: osk (.95)
    // speaking, obr (.97) with the mic off.
    ..coreMul = switch (look) {
      OrbLook.speak => orbSpeakPulse(0),
      OrbLook.dim => orbBreath(0),
      _ => 1,
    }
    ..auroraOpacity = orbAuroraOpacity(look)
    ..filter = orbFilterFor(look);
  final box = Size.square(size);
  return SizedBox.fromSize(
    size: box,
    child: Stack(
      clipBehavior: Clip.none,
      fit: StackFit.expand,
      children: [
        for (final layer in OrbLayer.values)
          CustomPaint(
            size: box,
            painter: VoiceOrbPainter(sim: sim, layer: layer),
          ),
      ],
    ),
  );
}

void main() {
  Future<void> setSurface(WidgetTester tester) async {
    tester.view.physicalSize = const Size(_stage * 4, _stage * 2);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('live orb, each look', (tester) async {
    await setSurface(tester);
    Widget orb(
      OrbPhase phase, {
      double level = 0,
      bool hearing = false,
      bool micOff = false,
      Color accent = _violet,
      double size = 250,
      bool small = false,
    }) => VoiceOrb(
      phase: phase,
      accent: accent,
      level: level,
      hearing: hearing,
      micOff: micOff,
      size: size,
      small: small,
    );
    final shots = [
      _Shot('listening', orb(OrbPhase.listening)),
      _Shot('hearing', orb(OrbPhase.listening, hearing: true, level: .8)),
      _Shot('thinking', orb(OrbPhase.thinking)),
      _Shot('speaking', orb(OrbPhase.speaking, accent: _pink)),
      _Shot('paused', orb(OrbPhase.paused)),
      _Shot('mic-off', orb(OrbPhase.paused, micOff: true)),
      _Shot('listening-orange', orb(OrbPhase.listening, accent: _orange)),
      _Shot(
        'small-24',
        orb(OrbPhase.listening, accent: _orange, size: 24, small: true),
      ),
    ];
    await tester.pumpWidget(_sheet(shots));
    // About two and a half seconds of frames.
    for (var i = 0; i < 150; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    if (_dir == null) return;
    await _write(tester, _sheetKey, 'orb-live-sheet.png');
    for (final s in shots) {
      await _write(tester, s.key, 'orb-live-${s.name}.png');
    }
  });

  testWidgets('the board mock-ups, blobs at rest', (tester) async {
    await setSurface(tester);
    final shots = [
      _Shot(
        'v1-listening',
        _frozen(
          OrbLook.listen,
          accent: _violet,
          k: .8,
          lv: .3,
          amp: .6,
          hf: .9,
        ),
      ),
      _Shot(
        'v2-hearing',
        _frozen(
          OrbLook.hear,
          accent: _violet,
          k: .94,
          lv: .8,
          amp: 1.3,
          hf: .9,
        ),
      ),
      _Shot(
        'v3-thinking',
        _frozen(
          OrbLook.think,
          accent: _violet,
          k: .78,
          lv: .22,
          amp: .5,
          hf: .3,
        ),
      ),
      _Shot(
        'v4-speaking',
        _frozen(
          OrbLook.speak,
          accent: _pink,
          k: .94,
          lv: .75,
          amp: 1.3,
          hf: .9,
        ),
      ),
      _Shot(
        'v7-mic-off',
        _frozen(OrbLook.dim, accent: _violet, k: .7, lv: .1, amp: .2, hf: 1),
      ),
      _Shot(
        'pause',
        _frozen(
          OrbLook.pause,
          accent: _violet,
          k: .62,
          lv: .05,
          amp: .1,
          hf: 1,
        ),
      ),
      _Shot(
        'listening-orange',
        _frozen(
          OrbLook.listen,
          accent: _orange,
          k: .8,
          lv: .3,
          amp: .6,
          hf: .9,
        ),
      ),
      _Shot(
        'small-24',
        _frozen(
          OrbLook.listen,
          accent: _orange,
          k: .8,
          lv: .3,
          amp: .6,
          hf: .9,
          size: 24,
          small: true,
        ),
      ),
    ];
    await tester.pumpWidget(_sheet(shots));
    await tester.pump();
    if (_dir == null) return;
    await _write(tester, _sheetKey, 'orb-static-sheet.png');
    for (final s in shots) {
      await _write(tester, s.key, 'orb-static-${s.name}.png');
    }
  });
}
