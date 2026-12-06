import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:tempo/src/views/assistant/assistant_orb_look.dart';
import 'package:tempo/src/views/assistant/assistant_orb_motion.dart';

/// Draws the small assistant orb from an [OrbFrame].
///
/// It follows the board's `.orbv` in the order the board stacks it: the halo,
/// the ring, the core's outer glow, then the core with its fill, inset
/// shadows, six blobs, aurora and gloss, clipped to a circle. Everything soft
/// is a gradient rather than a blur, so a frame has no offscreen pass however
/// many orbs are on the page.
///
/// One painter lives as long as its widget and repaints when [frame] changes.
class AssistantOrbPainter extends CustomPainter {
  AssistantOrbPainter(this.frame) : super(repaint: frame);

  final OrbFrame frame;

  OrbLook? _look;

  static final _coreClip = RRect.fromRectXY(
    Rect.fromCircle(center: Offset.zero, radius: 0.5),
    0.5,
    0.5,
  );
  static const _coreBox = Rect.fromLTRB(-0.5, -0.5, 0.5, 0.5);

  /// Below this size the finest parts cannot be seen and are skipped.
  static const _liteBelow = 32.0;

  OrbLook _lookFor(double px, double lv) {
    final spec = frame.spec;
    final haloOpacity = spec.haloOpacity ?? 0.34 + 0.45 * lv;
    final look = _look;
    if (look != null &&
        look.matches(
          accent: frame.accent,
          dim: spec.dim,
          auroraOpacity: spec.auroraOpacity,
          ringOpacity: spec.ringOpacity,
          haloOpacity: haloOpacity,
          lv: lv,
          px: px,
        )) {
      return look;
    }
    return _look = OrbLook(
      accent: frame.accent,
      dim: spec.dim,
      auroraOpacity: spec.auroraOpacity,
      ringOpacity: spec.ringOpacity,
      haloOpacity: haloOpacity,
      lv: lv,
      px: px,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final px = size.shortestSide;
    if (px <= 0) return;
    final spec = frame.spec;
    final swell = frame.swell;
    final lv =
        OrbMoodSpec.restingLevel + (1 - OrbMoodSpec.restingLevel) * swell;
    final look = _lookFor(px, lv);
    // The halo, the ring and the core follow the voice; only the core also
    // takes the pulse.
    final k = orbBaseScale(px, dim: spec.dim) * (1 + 0.25 * swell);
    final kCore = k * orbPulseScale(spec.pulse, frame.pulse);
    final lite = px < _liteBelow;

    canvas.save();
    canvas.translate(px / 2, px / 2);

    canvas.save();
    canvas.scale(px * k);
    canvas.drawCircle(Offset.zero, OrbLook.haloReach, look.halo);
    canvas.restore();

    _ring(canvas, look, px, k, lite);

    canvas.save();
    canvas.scale(px * kCore);
    final glow = look.glowPaint;
    if (glow != null) canvas.drawCircle(Offset.zero, look.glowReach, glow);
    canvas.clipRRect(_coreClip);
    canvas.drawRect(_coreBox, look.coreFill);
    if (!lite) {
      canvas.drawRect(_coreBox, look.insetDark);
      canvas.drawRect(_coreBox, look.insetLight);
    }
    for (var i = 0; i < orbBlobs.length; i++) {
      final blob = orbBlobs[i];
      if (lite && blob.minor) continue;
      _blob(canvas, blob, look.blobPaints[i], frame.blobs[i]);
    }
    canvas.save();
    canvas.rotate(2 * math.pi * frame.aurora);
    canvas.drawCircle(Offset.zero, 0.75, look.aurora);
    canvas.restore();
    // The gloss: a pale ellipse near the top left, a dark one off the bottom.
    canvas.save();
    canvas.translate(-0.16, -0.32);
    canvas.scale(0.6, 0.4);
    canvas.drawCircle(Offset.zero, 1, look.glossTop);
    canvas.restore();
    canvas.drawRect(_coreBox, look.glossBottom);
    canvas.restore();

    canvas.restore();
  }

  void _blob(Canvas canvas, OrbBlob b, Paint paint, double turns) {
    final p = orbThereAndBack(turns);
    final grow = 1 + (b.grow - 1) * p;
    final reach = orbBlobReach(b);
    canvas.save();
    canvas.translate(b.cx, b.cy);
    canvas.rotate((b.turn + (b.turnTo - b.turn) * p) * math.pi / 180);
    canvas.translate(b.slide.dx * p * b.width, b.slide.dy * p * b.height);
    canvas.scale(b.width / 2 * reach * grow, b.height / 2 * reach * grow);
    canvas.drawCircle(Offset.zero, 1, paint);
    canvas.restore();
  }

  void _ring(Canvas canvas, OrbLook look, double px, double k, bool lite) {
    final rings = OrbRings.of(frame.spec.wave);
    // The ring's box is 150% of the orb and holds 200 units, and the whole
    // ring sits inside the same scale as the core.
    final scale = 0.0075 * px * k;
    // The board draws the chat sizes with strokes that keep their pixel width
    // however the ring is scaled.
    final line = math.max(1.0, px / 120) / scale;
    canvas.save();
    canvas.scale(scale);
    canvas.rotate(2 * math.pi * frame.ring);
    if (!lite) {
      canvas.drawPath(rings.inner, look.ringOuter..strokeWidth = 0.7 * line);
    }
    canvas.drawPath(rings.outer, look.ringGlowWide..strokeWidth = 5.2 * line);
    canvas.drawPath(rings.outer, look.ringGlowNarrow..strokeWidth = 2.6 * line);
    canvas.drawPath(rings.outer, look.ringLine..strokeWidth = 1.4 * line);
    canvas.restore();
  }

  @override
  bool shouldRepaint(AssistantOrbPainter old) => old.frame != frame;
}
