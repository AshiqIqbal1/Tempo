import 'package:flutter/material.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/theme/theme.dart';

/// The colour of the orb in [phase], from the cover [accent]. Each state has
/// its own, so the state reads without any movement (Remove animations).
Color orbColor(OrbPhase phase, Color accent) {
  final hsl = HSLColor.fromColor(accent);
  switch (phase) {
    case OrbPhase.listening:
      return accent;
    case OrbPhase.paused:
      return Color.lerp(accent, const Color(0xFF3A3A44), 0.75)!;
    case OrbPhase.thinking:
      return hsl
          .withHue((hsl.hue + 40) % 360)
          .withLightness((hsl.lightness - 0.08).clamp(0.0, 1.0))
          .toColor();
    case OrbPhase.speaking:
      return hsl
          .withLightness((hsl.lightness + 0.16).clamp(0.0, 1.0))
          .toColor();
  }
}

String orbLabel(OrbPhase phase) => switch (phase) {
  OrbPhase.paused => 'Paused',
  OrbPhase.listening => 'Listening',
  OrbPhase.thinking => 'Thinking',
  OrbPhase.speaking => 'Speaking',
};

/// The voice mode orb: a gradient ball tinted from the cover accent.
///
/// With motion it breathes (faster while thinking) and swells with the voice
/// while listening. With Remove animations on, or Motion off in Appearance,
/// it is a still ball whose colour changes with the state.
class VoiceOrb extends StatefulWidget {
  const VoiceOrb({
    super.key,
    required this.phase,
    required this.accent,
    this.level = 0,
    this.onTap,
  });

  final OrbPhase phase;
  final Color accent;

  /// How loud the person is, 0 to 1. Only used while listening.
  final double level;
  final VoidCallback? onTap;

  static const double baseSize = 168;
  static const double boxSize = 280;

  @override
  State<VoiceOrb> createState() => _VoiceOrbState();
}

class _VoiceOrbState extends State<VoiceOrb>
    with SingleTickerProviderStateMixin {
  late final AnimationController _breath = AnimationController(vsync: this);

  Duration get _period => switch (widget.phase) {
    OrbPhase.thinking => const Duration(milliseconds: 900),
    OrbPhase.speaking => const Duration(milliseconds: 1400),
    OrbPhase.listening => const Duration(milliseconds: 2600),
    OrbPhase.paused => const Duration(milliseconds: 4000),
  };

  void _sync(bool motion) {
    if (!motion || widget.phase == OrbPhase.paused) {
      _breath.stop();
      return;
    }
    _breath.duration = _period;
    if (!_breath.isAnimating) _breath.repeat(reverse: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync(context.motionEnabled);
  }

  @override
  void didUpdateWidget(VoiceOrb old) {
    super.didUpdateWidget(old);
    if (old.phase != widget.phase) {
      _breath.stop();
      _sync(context.motionEnabled);
    }
  }

  @override
  void dispose() {
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final motion = context.motionEnabled;
    final color = orbColor(widget.phase, widget.accent);
    final level = widget.phase == OrbPhase.listening
        ? widget.level.clamp(0.0, 1.0)
        : 0.0;
    final size = VoiceOrb.baseSize * (motion ? 1 + 0.22 * level : 1);
    final glide = context.motion(const Duration(milliseconds: 220));
    final hint = switch (widget.phase) {
      OrbPhase.paused => 'Tap to talk',
      OrbPhase.listening => '',
      OrbPhase.thinking || OrbPhase.speaking => 'Tap to interrupt',
    };

    return Semantics(
      button: widget.onTap != null,
      label: orbLabel(widget.phase),
      hint: hint.isEmpty ? null : hint,
      onTap: widget.onTap,
      excludeSemantics: true,
      child: GestureDetector(
        key: const Key('voice-orb'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: SizedBox.square(
          dimension: VoiceOrb.boxSize,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // The glow around the ball. It is the only part that breathes,
              // so the ball itself stays the size of the voice.
              AnimatedBuilder(
                animation: _breath,
                builder: (context, _) {
                  final t = motion
                      ? Curves.easeInOut.transform(_breath.value)
                      : 0.0;
                  return Transform.scale(
                    scale: 1 + 0.10 * t,
                    child: AnimatedContainer(
                      key: const Key('voice-orb-halo'),
                      duration: glide,
                      width: VoiceOrb.boxSize * 0.92,
                      height: VoiceOrb.boxSize * 0.92,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: [
                            color.withValues(alpha: 0.30),
                            color.withValues(alpha: 0.0),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
              AnimatedContainer(
                key: const Key('voice-orb-core'),
                duration: glide,
                curve: Curves.easeOut,
                width: size,
                height: size,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      center: const Alignment(-0.3, -0.4),
                      radius: 0.95,
                      colors: [
                        color,
                        Color.lerp(color, const Color(0xFF000000), 0.5)!,
                      ],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: color.withValues(alpha: 0.35),
                        blurRadius: 40,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
