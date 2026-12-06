import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/assistant_orb_motion.dart';
import 'package:tempo/src/views/assistant/assistant_orb_painter.dart';

/// What the small orb is doing. It is the same orb as voice mode, drawn small
/// for the chat page: the title, the box, each reply and the thinking step.
enum AssistantOrbMood { idle, listening, thinking, speaking, dim }

/// The live orb at a small size, tinted from the cover accent.
///
/// It is the orb of the original voice mode board: a glossy ball of soft
/// moving colour with a thin wobbling ring and a halo. With motion it moves as
/// the mood says; with Remove animations on, Motion off in Appearance, or
/// [still], it is one still frame and runs no ticker. [level] (0 to 1) swells
/// it with the voice while listening.
///
/// The widget is exactly [size] wide and tall. The halo and the ring may reach
/// past that when the voice swells it, without taking any room. It is
/// decoration for the screen reader; wrap it if it needs a label.
class AssistantOrb extends StatefulWidget {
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
  /// A new colour glides in over 1.1 s.
  final Color? accent;

  /// How loud the person is, 0 to 1. Only used while listening.
  final double level;

  /// Draw it without moving, such as for an old reply.
  final bool still;

  @override
  State<AssistantOrb> createState() => _AssistantOrbState();
}

OrbMoodSpec _specFor(AssistantOrbMood mood) => switch (mood) {
  AssistantOrbMood.idle => OrbMoodSpec.idle,
  AssistantOrbMood.listening => OrbMoodSpec.listening,
  AssistantOrbMood.thinking => OrbMoodSpec.thinking,
  AssistantOrbMood.speaking => OrbMoodSpec.speaking,
  AssistantOrbMood.dim => OrbMoodSpec.off,
};

class _AssistantOrbState extends State<AssistantOrb>
    with SingleTickerProviderStateMixin {
  // The orb draws from one frame model and one painter for its whole life. The
  // ticker moves the frame and the painter repaints on its own, so a running
  // orb never rebuilds this widget.
  late final OrbFrame _frame = OrbFrame(
    accent: const Color(0xFFFF5A36),
    spec: _specFor(widget.mood),
  );
  late final AssistantOrbPainter _painter = AssistantOrbPainter(_frame);
  late final Ticker _ticker = createTicker(_tick);

  Duration _last = Duration.zero;
  double _owed = 0;
  int _ticks = 0;
  bool _visible = true;
  bool _watching = false;
  ScrollPosition? _scroll;

  /// False until the first colour is set, which is simply there; later ones
  /// glide.
  bool _frameStarted = false;

  /// True when the orb is allowed to move at all.
  bool _moves = false;

  /// Orbs this small repaint at half the frame rate. Their parts take seconds
  /// to move and a dozen of them may be on the page.
  double get _interval => widget.size < 48 ? 1 / 30 : 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _watchScroll();
    _apply();
  }

  @override
  void didUpdateWidget(AssistantOrb old) {
    super.didUpdateWidget(old);
    _apply();
  }

  /// Bring the frame in line with the widget: mood, voice, colour, and
  /// whether the ticker should run.
  void _apply() {
    _moves = !widget.still && context.motionEnabled;
    _frame.spec = _specFor(widget.mood);
    final colour = widget.accent ?? context.accent.color;
    if (!_moves) {
      // One still frame: nothing turned, the colour jumps.
      _frame
        ..rest()
        ..aim(colour, glide: false);
      _ticker.stop();
    } else {
      _frame.levelTarget = _frame.spec.listens
          ? widget.level.clamp(0.0, 1.0)
          : 0;
      _frame.aim(colour, glide: _frameStarted);
      _syncTicker();
    }
    _frameStarted = true;
    _frame.changed();
  }

  void _syncTicker() {
    final run = _moves && _visible;
    if (run && !_ticker.isActive) {
      _last = Duration.zero;
      _owed = 0;
      _ticks = 0;
      _ticker.start();
    } else if (!run && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _tick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    _owed += dt;
    // Look about every eighth frame, and on the first, whether a scroll view
    // has moved the orb out of sight.
    if (_ticks++ % 8 == 0 && !_onScreen()) {
      _visible = false;
      _ticker.stop();
      return;
    }
    if (_owed < _interval) return;
    _frame.advance(_owed);
    _owed = 0;
    _frame.changed();
  }

  // ---- visibility inside a scroll view ----

  void _watchScroll() {
    final position = Scrollable.maybeOf(context)?.position;
    if (position == _scroll) return;
    _scroll?.removeListener(_scrolled);
    _scroll = position?..addListener(_scrolled);
  }

  void _scrolled() {
    // The scroll has not been laid out yet; look once the frame is done.
    if (_watching) return;
    _watching = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _watching = false;
      if (!mounted) return;
      final visible = _onScreen();
      if (visible == _visible) return;
      _visible = visible;
      _syncTicker();
    });
  }

  /// Whether the orb, and the glow around it, is inside the scroll view it
  /// sits in. Always true outside a scroll view.
  bool _onScreen() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return true;
    final RenderObject? viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport is! RenderBox || !viewport.hasSize) return true;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: viewport);
    final rect = (topLeft & box.size).inflate(widget.size * 0.25);
    return rect.overlaps(Offset.zero & viewport.size);
  }

  @override
  void dispose() {
    _scroll?.removeListener(_scrolled);
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: widget.size,
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: CustomPaint(painter: _painter, size: Size.square(widget.size)),
        ),
      ),
    );
  }
}
