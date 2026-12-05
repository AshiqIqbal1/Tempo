import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';

/// What the small orb is doing. It is the same orb as voice mode, drawn small
/// for the chat page: the title, the box, each reply and the thinking step.
enum AssistantOrbMood { idle, listening, thinking, speaking, dim }

/// The live orb at a small size, tinted from the cover accent.
///
/// With motion it moves as the mood says; with Remove animations on, or Motion
/// off in Appearance, it is still. [level] (0 to 1) swells it with the voice
/// while listening.
class AssistantOrb extends StatelessWidget {
  const AssistantOrb({
    super.key,
    required this.size,
    this.mood = AssistantOrbMood.idle,
    this.accent,
    this.level = 0,
    this.still = false,
  });

  final double size;
  final AssistantOrbMood mood;

  /// The orb's colour. Defaults to the accent of the cover that is playing.
  final Color? accent;
  final double level;

  /// Draw it without moving, such as for an old reply.
  final bool still;

  @override
  Widget build(BuildContext context) {
    // A stand-in: the orb itself is built by the orb task.
    final color = accent ?? context.accent.color;
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            center: const Alignment(-0.3, -0.4),
            colors: [color, Color.lerp(color, const Color(0xFF000000), 0.5)!],
          ),
        ),
      ),
    );
  }
}
