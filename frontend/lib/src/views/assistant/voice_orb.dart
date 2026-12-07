import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/voice_orb_painter.dart';

String orbLabel(OrbPhase phase) => switch (phase) {
  OrbPhase.paused => 'Paused',
  OrbPhase.listening => 'Listening',
  OrbPhase.thinking => 'Thinking',
  OrbPhase.speaking => 'Speaking',
};

/// The look of the orb for what the voice controller is doing.
OrbLook orbLookOf(
  OrbPhase phase, {
  bool hearing = false,
  bool micOff = false,
}) => switch (phase) {
  OrbPhase.paused => micOff ? OrbLook.dim : OrbLook.pause,
  OrbPhase.listening => hearing ? OrbLook.hear : OrbLook.listen,
  OrbPhase.thinking => OrbLook.think,
  OrbPhase.speaking => OrbLook.speak,
};

/// The voice mode orb, as drawn on the original design board: a ball of soft
/// moving colour with a bright gloss at the top left, a halo, and a thin
/// wavy ring floating clear of it, all in the cover [accent].
///
/// One ticker drives everything and the painters repaint on it, so the widget
/// tree does not rebuild per frame. With Remove animations on, or Motion off
/// in Appearance, it is a still orb: the ring is drawn once, k is .8 (.62
/// paused), the level .3, and the paused and mic-off filters still tell the
/// state.
///
/// The orb paints outside its box (the halo and the ring reach 75% of [size]
/// from the centre, the glow further), so do not clip it.
class VoiceOrb extends StatefulWidget {
  const VoiceOrb({
    super.key,
    required this.phase,
    required this.accent,
    this.level = 0,
    this.hearing = false,
    this.micOff = false,
    this.size = 250,
    this.small = false,
    this.waiting = false,
    this.onTap,
  });

  final OrbPhase phase;

  /// The cover colour, as it is (the design's --o1). It glides to a new one
  /// over 1.1 s.
  final Color accent;

  /// How loud the person is, 0 to 1. Only used while listening and [hearing].
  final double level;

  /// Listening, and words are coming in: the board's "Hearing you" look.
  final bool hearing;

  /// With [phase] paused: the board's grey "idle dim" look.
  final bool micOff;

  /// The orb box, the design's --sz. The core is [size] x k wide.
  final double size;

  /// Chat sizes: a stronger ring, so it shows at a few dozen dp.
  final bool small;

  /// With [phase] paused: the orb waits for "hey Tempo".
  final bool waiting;
  final VoidCallback? onTap;

  @override
  State<VoiceOrb> createState() => _VoiceOrbState();
}

class _VoiceOrbState extends State<VoiceOrb>
    with SingleTickerProviderStateMixin {
  late final OrbSim _sim = OrbSim(widget.accent);
  late final Ticker _ticker = createTicker(_tick);
  Duration _last = Duration.zero;
  bool _motion = true;

  OrbLook get _look =>
      orbLookOf(widget.phase, hearing: widget.hearing, micOff: widget.micOff);

  void _tick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1000;
    _last = elapsed;
    _sim.advance(dt < 0 ? 0 : dt);
  }

  void _sync() {
    _sim
      ..look = _look
      ..small = widget.small
      ..level = widget.level;
    _sim.setAccent(widget.accent, glide: _motion);
    if (_motion) {
      if (!_ticker.isActive) {
        _last = Duration.zero;
        _ticker.start();
      }
      _sim.repaint();
    } else {
      if (_ticker.isActive) _ticker.stop();
      _sim.settle();
    }
  }

  @override
  void initState() {
    super.initState();
    // The first frame already has its numbers, so nothing pops in.
    _sim
      ..look = _look
      ..small = widget.small
      ..level = widget.level
      ..advance(0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion = context.motionEnabled;
    _sync();
  }

  @override
  void didUpdateWidget(VoiceOrb old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _sim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hint = switch (widget.phase) {
      OrbPhase.paused => 'Tap to talk',
      OrbPhase.listening => '',
      OrbPhase.thinking || OrbPhase.speaking => 'Tap to interrupt',
    };
    final box = Size.square(widget.size);

    return Semantics(
      button: widget.onTap != null,
      label: widget.waiting && widget.phase == OrbPhase.paused
          ? 'Waiting for Hey Tempo'
          : orbLabel(widget.phase),
      hint: hint.isEmpty ? null : hint,
      onTap: widget.onTap,
      excludeSemantics: true,
      child: GestureDetector(
        key: const Key('voice-orb'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: SizedBox.fromSize(
          size: box,
          child: RepaintBoundary(
            child: Stack(
              clipBehavior: Clip.none,
              fit: StackFit.expand,
              children: [
                CustomPaint(
                  key: const Key('voice-orb-halo'),
                  size: box,
                  willChange: true,
                  painter: VoiceOrbPainter(sim: _sim, layer: OrbLayer.halo),
                ),
                CustomPaint(
                  key: const Key('voice-orb-ring'),
                  size: box,
                  willChange: true,
                  painter: VoiceOrbPainter(sim: _sim, layer: OrbLayer.ring),
                ),
                CustomPaint(
                  key: const Key('voice-orb-core'),
                  size: box,
                  willChange: true,
                  painter: VoiceOrbPainter(sim: _sim, layer: OrbLayer.core),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
