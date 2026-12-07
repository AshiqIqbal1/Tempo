import 'dart:async';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/appearance.dart';
import 'package:tempo/src/theme/appearance_providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/voice_mini_player.dart';
import 'package:tempo/src/views/assistant/voice_orb.dart';
import 'package:tempo/src/views/assistant/voice_words.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/wash.dart';

/// Full-screen voice mode slides up over everything, including the nav bar.
/// With Motion off, or Remove animations on, it simply appears.
///
/// A swipe down pulls the page with the finger, as a sheet: [VoicePage] sets
/// how far the route is shown while the finger moves.
Route<void> voicePageRoute(BuildContext context) =>
    VoiceRoute(slide: context.motion(const Duration(milliseconds: 280)));

/// The route of voice mode. It slides up from the bottom, and a swipe down
/// drives the same slide, so the page follows the finger.
class VoiceRoute extends PageRouteBuilder<void> {
  VoiceRoute({required Duration slide})
    : super(
        fullscreenDialog: true,
        transitionDuration: slide,
        reverseTransitionDuration: slide,
        pageBuilder: (_, _, _) => const VoicePage(),
        transitionsBuilder: (context, animation, _, child) {
          // While a finger holds the page the slide follows it one to one.
          final held = Navigator.of(context).userGestureInProgress;
          return SlideTransition(
            position: Tween(begin: const Offset(0, 1), end: Offset.zero)
                .chain(
                  CurveTween(curve: held ? Curves.linear : Curves.easeOutCubic),
                )
                .animate(animation),
            child: child,
          );
        },
      );

  /// Whether a swipe can move the page now.
  bool get canFollow => isCurrent && controller != null;

  /// How much of the page is shown: 1 is all of it, 0 is none.
  double get shown => controller?.value ?? 1;

  set shown(double value) => controller?.value = value.clamp(0.0, 1.0);

  /// Brings the page back after a swipe that did not leave.
  Future<void> springBack(Duration duration) =>
      controller?.animateTo(1, duration: duration, curve: Curves.easeOut) ??
      Future.value();

  /// The slide is still moving.
  bool get moving => controller?.isAnimating ?? false;
}

/// Voice mode: an orb that listens, thinks and speaks, hands free. It listens
/// until it is left: swipe down or press back, lock the phone or leave the
/// app. Tap the orb to talk over the voice.
class VoicePage extends ConsumerStatefulWidget {
  const VoicePage({super.key});

  @override
  ConsumerState<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends ConsumerState<VoicePage>
    with WidgetsBindingObserver {
  late final VoiceController _voice;
  bool _leaving = false;

  // A swipe that is pulling the page down.
  VoiceRoute? _dragRoute;
  NavigatorState? _dragNavigator;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _voice = ref.read(voiceControllerProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_voice.start());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// A phone that is locked, or an app that went to the background, leaves
  /// voice mode and with it the microphone, which is never left open behind
  /// the person's back.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _close();
    }
  }

  void _leave() {
    if (_leaving) return;
    _leaving = true;
    unawaited(_voice.leave());
  }

  void _close() {
    _leave();
    if (mounted) Navigator.of(context).maybePop();
  }

  // ---- swipe down ----

  /// The fastest swipe, in logical pixels a second, that leaves however short
  /// it was.
  static const _flingVelocity = 700.0;

  /// How far down, as a share of the page, a slow swipe has to be to leave.
  static const _leaveShare = 0.25;

  void _dragStart(DragStartDetails details) {
    final route = ModalRoute.of(context);
    if (route is! VoiceRoute || !route.canFollow) return;
    _dragRoute = route;
    _dragNavigator = Navigator.of(context)..didStartUserGesture();
  }

  void _dragUpdate(DragUpdateDetails details) {
    final route = _dragRoute;
    final height = context.size?.height;
    if (route == null || height == null || height <= 0) return;
    route.shown -= (details.primaryDelta ?? 0) / height;
  }

  void _dragEnd(DragEndDetails details) {
    final route = _dragRoute;
    final navigator = _dragNavigator;
    _dragRoute = null;
    _dragNavigator = null;
    if (route == null || navigator == null) return;
    final velocity = details.primaryVelocity ?? 0;
    final leave = velocity.abs() >= _flingVelocity
        ? velocity > 0
        : route.shown < 1 - _leaveShare;
    if (leave) {
      _leave();
      navigator.pop();
    } else {
      unawaited(
        route.springBack(context.motion(const Duration(milliseconds: 180))),
      );
    }
    // The finger is let go when the page has stopped moving.
    void done() {
      final animation = route.animation;
      if (route.moving || animation == null) return;
      animation.removeListener(done);
      navigator.didStopUserGesture();
    }

    final animation = route.animation;
    if (route.moving && animation != null) {
      animation.addListener(done);
    } else {
      navigator.didStopUserGesture();
    }
  }

  void _dragCancel() {
    final route = _dragRoute;
    final navigator = _dragNavigator;
    _dragRoute = null;
    _dragNavigator = null;
    if (route == null || navigator == null) return;
    route.shown = 1;
    navigator.didStopUserGesture();
  }

  @override
  Widget build(BuildContext context) {
    final voice = ref.watch(voiceControllerProvider);
    // A call was confirmed and the phone app is opening: voice mode has let go
    // of the microphone and the audio, and the page closes at once.
    ref.listen<bool>(voiceControllerProvider.select((v) => v.handedOff), (
      _,
      handedOff,
    ) {
      if (handedOff) _close();
    });
    final settings = ref.watch(assistantSettingsProvider);
    final c = context.colors;
    final words = voiceWords(voice, captions: settings.captions);

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _leave();
      },
      child: Scaffold(
        backgroundColor: c.bg,
        body: GestureDetector(
          key: const Key('voice-page'),
          behavior: HitTestBehavior.opaque,
          onVerticalDragStart: _dragStart,
          onVerticalDragUpdate: _dragUpdate,
          onVerticalDragEnd: _dragEnd,
          onVerticalDragCancel: _dragCancel,
          // The shallow wash of the Library and the Ask page, with the soft
          // glow of the board behind the orb.
          child: AccentWash.header(
            height: TempoTokens.size.washHeight,
            strength: TempoTokens.wash.soft,
            child: _Glow(
              child: SafeArea(
                child: Column(
                  children: [
                    const _Handle(),
                    Expanded(
                      child: _Stage(
                        words: words,
                        level: voice.level,
                        onOrbTap: () => unawaited(_voice.onOrbTap()),
                        onOpenSettings: () => unawaited(_voice.openSettings()),
                      ),
                    ),
                    // What is playing, under the orb and its words. On its
                    // side the phone has it under the words, beside the orb.
                    if (!context.landscape)
                      const VoiceMiniPlayer(
                        padding: EdgeInsets.fromLTRB(16, 8, 16, 12),
                      ),
                    _Hint(words.hint),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The colour the orb is drawn in: the cover as it is, which the board does
/// not lighten, or the colour Appearance asks for when it is not the cover.
Color _orbAccent(BuildContext context, AccentSource source, MediaItem? item) {
  if (source != AccentSource.cover) return context.accent.color;
  return coverOrbColor(readAccentField(item?.extras?['accent']));
}

/// The board's drag handle: a 44 by 5 bar in a 40 high row.
class _Handle extends StatelessWidget {
  const _Handle();

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 40,
    child: Center(
      child: Container(
        key: const Key('voice-handle'),
        width: 44,
        height: 5,
        decoration: BoxDecoration(
          color: const Color(0x47FFFFFF),
          borderRadius: BorderRadius.circular(3),
        ),
      ),
    ),
  );
}

/// The soft glow behind the orb: the cover colour at 15%, an ellipse 440 by
/// 420 centred 44% down the page, gone by 72% of its radius.
class _Glow extends ConsumerWidget {
  const _Glow({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final handler = ref.watch(audioHandlerProvider);
    final source = ref.watch(appearanceProvider.select((a) => a.accentSource));
    return StreamBuilder<MediaItem?>(
      stream: handler.mediaItem,
      initialData: handler.mediaItem.valueOrNull,
      builder: (context, snapshot) {
        final accent = _orbAccent(context, source, snapshot.data);
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: accent),
                  duration: context.motion(const Duration(milliseconds: 1100)),
                  curve: Curves.ease,
                  builder: (context, glow, _) => CustomPaint(
                    key: const Key('voice-glow'),
                    painter: _GlowPainter(glow ?? accent),
                  ),
                ),
              ),
            ),
            _OrbAccent(accent: accent, child: child),
          ],
        );
      },
    );
  }
}

/// Hands the orb its colour without every layer asking for it.
class _OrbAccent extends InheritedWidget {
  const _OrbAccent({required this.accent, required super.child});

  final Color accent;

  static Color of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_OrbAccent>()!.accent;

  @override
  bool updateShouldNotify(_OrbAccent old) => old.accent != accent;
}

class _GlowPainter extends CustomPainter {
  const _GlowPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const rx = 440.0, ry = 420.0;
    final centre = Offset(size.width / 2, size.height * 0.44);
    canvas.save();
    canvas.translate(centre.dx, centre.dy);
    canvas.scale(1, ry / rx);
    canvas.drawCircle(
      Offset.zero,
      rx,
      Paint()
        ..shader = RadialGradient(
          colors: [color.withValues(alpha: 0.15), color.withValues(alpha: 0)],
          stops: const [0, 0.72],
        ).createShader(Rect.fromCircle(center: Offset.zero, radius: rx)),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlowPainter old) => old.color != color;
}

/// The orb and the words under it, centred in the free height, 30 apart. The
/// words keep a minimum height, so the orb does not jump as they change.
class _Stage extends StatelessWidget {
  const _Stage({
    required this.words,
    required this.level,
    required this.onOrbTap,
    required this.onOpenSettings,
  });

  final VoiceWords words;
  final double level;
  final VoidCallback onOrbTap;
  final VoidCallback onOpenSettings;

  static const _gap = 30.0;
  static const _wordsMin = 118.0;
  static const _orbSize = 250.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        if (context.landscape) return _sideBySide(context, box);
        // A short phone gives the orb what is left after the words.
        final size = math.min(
          _orbSize,
          math.max(140.0, box.maxHeight - _wordsMin - _gap - 8),
        );
        return Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                VoiceOrb(
                  phase: words.phase,
                  accent: _OrbAccent.of(context),
                  level: level,
                  hearing: words.hearing,
                  micOff: words.dim,
                  waiting: words.waiting,
                  size: size,
                  onTap: onOrbTap,
                ),
                const SizedBox(height: _gap),
                _Say(words: words, onOpenSettings: onOpenSettings),
              ],
            ),
          ),
        );
      },
    );
  }

  /// On its side the phone is short, so the words sit beside the orb, which
  /// takes the height.
  Widget _sideBySide(BuildContext context, BoxConstraints box) {
    final size = math.min(_orbSize, box.maxHeight - _gap / 2);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            VoiceOrb(
              phase: words.phase,
              accent: _OrbAccent.of(context),
              level: level,
              hearing: words.hearing,
              micOff: words.dim,
              waiting: words.waiting,
              size: size,
              onTap: onOrbTap,
            ),
            const SizedBox(width: _gap),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      child: _Say(words: words, onOpenSettings: onOpenSettings),
                    ),
                  ),
                  const VoiceMiniPlayer(padding: EdgeInsets.only(top: 16)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The words under the orb, in the board's styles.
class _Say extends StatelessWidget {
  const _Say({required this.words, required this.onOpenSettings});

  final VoiceWords words;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    final headline = t.titleMedium.copyWith(
      fontSize: 25,
      height: 30 / 25,
      letterSpacing: -0.25,
      color: c.text,
    );
    final reply = t.body.copyWith(
      fontSize: 19,
      height: 27 / 19,
      fontWeight: FontWeight.w500,
      fontVariations: const [FontVariation('wght', 500)],
      color: c.text,
    );
    final sub = t.body.copyWith(color: c.textSecondary);
    final accent = context.accent.color;

    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: _Stage._wordsMin,
        maxWidth: 342,
      ),
      child: Semantics(
        container: true,
        liveRegion: true,
        child: Column(
          key: const Key('voice-say'),
          mainAxisSize: MainAxisSize.min,
          children: [
            if (words.transcript != null)
              Text.rich(
                key: const Key('voice-caption'),
                TextSpan(
                  style: headline,
                  children: [
                    TextSpan(text: words.transcript!.done),
                    TextSpan(
                      text: words.transcript!.tail,
                      style: TextStyle(color: c.textSecondary),
                    ),
                    // The caret after the word being said.
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Container(
                        key: const Key('voice-caret'),
                        width: 2,
                        height: 26,
                        margin: const EdgeInsets.only(left: 2),
                        color: accent,
                      ),
                    ),
                  ],
                ),
                textAlign: TextAlign.center,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
              ),
            if (words.headline != null)
              Text(
                words.headline!,
                key: const Key('voice-headline'),
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: headline,
              ),
            if (words.reply != null)
              Text.rich(
                key: const Key('voice-caption'),
                TextSpan(
                  style: reply,
                  children: [
                    for (final span in words.reply!)
                      TextSpan(
                        text: span.text,
                        style: span.bold
                            ? const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontVariations: [FontVariation('wght', 700)],
                              )
                            : null,
                      ),
                  ],
                ),
                textAlign: TextAlign.center,
                maxLines: 8,
                overflow: TextOverflow.ellipsis,
              ),
            if (words.sub != null) ...[
              const SizedBox(height: 8),
              Text.rich(
                key: const Key('voice-sub'),
                TextSpan(
                  style: sub,
                  children: [
                    TextSpan(text: words.sub),
                    if (words.dots) const WidgetSpan(child: _Dots()),
                  ],
                ),
                textAlign: TextAlign.center,
              ),
            ] else if (words.dots) ...[
              const SizedBox(height: 8),
              const _Dots(),
            ],
            if (words.upFirst != null) ...[
              const SizedBox(height: 12),
              _UpFirst(track: words.upFirst!),
            ],
            if (words.openSettings) ...[
              const SizedBox(height: 16),
              _OpenSettings(onPressed: onOpenSettings),
            ],
          ],
        ),
      ),
    );
  }
}

/// Three small dots that light one after the other: the assistant is working.
class _Dots extends StatefulWidget {
  const _Dots();

  @override
  State<_Dots> createState() => _DotsState();
}

class _DotsState extends State<_Dots> with SingleTickerProviderStateMixin {
  late final AnimationController _tick = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.motionEnabled) {
      if (!_tick.isAnimating) _tick.repeat();
    } else {
      _tick.stop();
    }
  }

  @override
  void dispose() {
    _tick.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: AnimatedBuilder(
        animation: _tick,
        builder: (context, _) => Row(
          key: const Key('voice-dots'),
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++)
              Container(
                width: 4,
                height: 4,
                margin: const EdgeInsets.symmetric(horizontal: 2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: c.textSecondary.withValues(
                    alpha: context.motionEnabled
                        ? 0.35 + 0.65 * _pulse(i)
                        : 0.7,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  double _pulse(int i) {
    final phase = (_tick.value - i * 0.2) % 1;
    return phase < 0.5 ? phase * 2 : (1 - phase) * 2;
  }
}

/// The song that is about to play: its cover, 36 across, and its name.
class _UpFirst extends ConsumerWidget {
  const _UpFirst({required this.track});

  final TrackModel track;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    const t = TempoTokens.type;
    final urls = ref.watch(mediaUrlsProvider);
    return Row(
      key: const Key('voice-up-first'),
      mainAxisSize: MainAxisSize.min,
      children: [
        TempoCover(
          url: urls.thumbnail(track.id).toString(),
          accent: track.accent,
          size: 36,
          radius: BorderRadius.circular(10),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            'Up first: ${track.title}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.bodySmall.copyWith(color: c.textSecondary),
          ),
        ),
      ],
    );
  }
}

/// The one button of voice mode: a filled pill, 34 high.
class _OpenSettings extends StatelessWidget {
  const _OpenSettings({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final accent = context.accent;
    const t = TempoTokens.type;
    return SizedBox(
      height: 34,
      child: FilledButton(
        key: const Key('voice-open-settings'),
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: accent.color,
          foregroundColor: accent.onColor,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          minimumSize: const Size(0, 34),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: const StadiumBorder(),
          textStyle: t.button.copyWith(fontSize: 13),
        ),
        child: const Text('Open settings'),
      ),
    );
  }
}

/// The line at the bottom: what a tap or a swipe does now.
class _Hint extends StatelessWidget {
  const _Hint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    return Semantics(
      container: true,
      child: Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsets.fromLTRB(28, 0, 28, 18),
        alignment: Alignment.topCenter,
        child: Text(
          text,
          key: const Key('voice-hint'),
          textAlign: TextAlign.center,
          // The board's hint is the faintest grey; here it is the lighter one,
          // which reads on the wash.
          style: t.bodySmall.copyWith(
            fontWeight: FontWeight.w500,
            fontVariations: const [FontVariation('wght', 500)],
            color: c.textSecondary,
          ),
        ),
      ),
    );
  }
}
