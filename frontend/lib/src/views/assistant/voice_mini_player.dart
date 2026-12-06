import 'dart:async';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/format.dart';
import 'package:tempo/src/widgets/queue_view.dart';
import 'package:tempo/src/widgets/track_row.dart';

/// The song that is playing, at the bottom of voice mode: a small pill with
/// its cover, its name and a play button. A tap on the pill opens the Now
/// playing card above it, with the full controls. A tap outside the card, a
/// swipe down on it or back closes it.
///
/// It talks to the player only. Nothing here starts or stops listening.
/// While nothing is playing or queued it takes no room.
class VoiceMiniPlayer extends ConsumerStatefulWidget {
  const VoiceMiniPlayer({super.key, this.padding = EdgeInsets.zero});

  /// Room around the pill. Nothing is drawn in it.
  final EdgeInsetsGeometry padding;

  @override
  ConsumerState<VoiceMiniPlayer> createState() => _VoiceMiniPlayerState();
}

class _VoiceMiniPlayerState extends ConsumerState<VoiceMiniPlayer>
    with SingleTickerProviderStateMixin {
  final _portal = OverlayPortalController();
  final _link = LayerLink();
  final _pillKey = GlobalKey();
  late final AnimationController _show;

  /// How wide the slot the pill sits in is: the card is as wide, up to a cap.
  double _slot = 0;

  /// How far a finger has pulled the card down.
  double _pull = 0;

  /// The card is on its way out.
  bool _closing = false;

  bool get _open => _portal.isShowing && !_closing;

  @override
  void initState() {
    super.initState();
    _show = AnimationController(vsync: this);
  }

  @override
  void dispose() {
    _show.dispose();
    super.dispose();
  }

  /// Moves the card to [target], over [duration] while motion is on.
  Future<void> _move(double target, Duration duration) {
    final d = context.motion(duration);
    if (d == Duration.zero) {
      _show.value = target;
      return Future.value();
    }
    return _show.animateTo(target, duration: d, curve: Curves.linear);
  }

  void _openCard() {
    if (_open) return;
    setState(() {
      _pull = 0;
      _closing = false;
      _portal.show();
    });
    unawaited(_move(1, const Duration(milliseconds: 220)));
  }

  Future<void> _closeCard() async {
    if (!_portal.isShowing || _closing) return;
    setState(() => _closing = true);
    await _move(0, const Duration(milliseconds: 180));
    if (!mounted || !_closing) return;
    setState(() {
      _closing = false;
      _pull = 0;
      _portal.hide();
    });
  }

  /// Gone at once, as when the song goes away.
  void _dropCard() {
    if (!_portal.isShowing) return;
    _closing = false;
    _show.value = 0;
    _portal.hide();
  }

  Future<void> _openQueue() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      constraints: context.landscape ? const BoxConstraints() : null,
      builder: (_) => const QueueSheet(),
    );
  }

  void _dragUpdate(DragUpdateDetails details) {
    setState(() => _pull = math.max(0, _pull + (details.primaryDelta ?? 0)));
  }

  void _dragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (velocity > 300 || _pull > 60) {
      unawaited(_closeCard());
    } else {
      setState(() => _pull = 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final handler = ref.watch(audioHandlerProvider);
    return StreamBuilder<MediaItem?>(
      stream: handler.mediaItem,
      initialData: handler.mediaItem.valueOrNull,
      builder: (context, snap) {
        final item = snap.data;
        if (item == null) {
          if (_portal.isShowing) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(_dropCard);
            });
          }
          return const SizedBox.shrink();
        }
        return PopScope(
          // Back closes the card before it leaves voice mode.
          canPop: !_portal.isShowing,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_closeCard());
          },
          child: Padding(
            padding: widget.padding,
            child: LayoutBuilder(
              builder: (context, box) {
                _slot = box.maxWidth;
                return OverlayPortal(
                  controller: _portal,
                  overlayChildBuilder: (context) => _overlay(context, handler),
                  child: Center(
                    child: CompositedTransformTarget(
                      link: _link,
                      child: _Pill(
                        key: _pillKey,
                        handler: handler,
                        item: item,
                        onOpen: _openCard,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _overlay(BuildContext context, TempoAudioHandler handler) {
    final cap = context.landscape ? 360.0 : 400.0;
    final width = math.min(cap, _slot.isFinite ? _slot : cap);
    // The card opens upward from the pill, so it may be as tall as the room
    // above the pill's bottom edge.
    final pill = _pillKey.currentContext?.findRenderObject() as RenderBox?;
    final top = MediaQuery.paddingOf(context).top + 8;
    final room = pill != null && pill.hasSize
        ? pill.localToGlobal(Offset(0, pill.size.height)).dy - top
        : double.infinity;
    return Stack(
      children: [
        Positioned.fill(
          child: Semantics(
            key: const Key('voice-now-barrier'),
            button: true,
            label: 'Close the song controls',
            onTap: () => unawaited(_closeCard()),
            excludeSemantics: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => unawaited(_closeCard()),
              onVerticalDragEnd: (details) {
                if ((details.primaryVelocity ?? 0) >= 0) {
                  unawaited(_closeCard());
                }
              },
              child: FadeTransition(
                opacity: _show,
                child: const ColoredBox(color: Color(0x59000000)),
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          top: 0,
          child: CompositedTransformFollower(
            link: _link,
            showWhenUnlinked: false,
            targetAnchor: Alignment.bottomCenter,
            followerAnchor: Alignment.bottomCenter,
            child: SizedBox(
              width: width,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: math.max(0, room)),
                child: GestureDetector(
                  onVerticalDragUpdate: _dragUpdate,
                  onVerticalDragEnd: _dragEnd,
                  child: AnimatedBuilder(
                    animation: _show,
                    builder: (context, child) {
                      final t = Curves.easeOutCubic.transform(_show.value);
                      return Opacity(
                        opacity: t,
                        child: Transform.translate(
                          offset: Offset(0, _pull + (1 - t) * 24),
                          child: child,
                        ),
                      );
                    },
                    child: _NowPlayingCard(
                      handler: handler,
                      onOpenQueue: _openQueue,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

String _coverUrl(WidgetRef ref, MediaItem item) =>
    (item.extras?['thumbUrl'] as String?) ??
    ref
        .read(mediaUrlsProvider)
        .thumbnail(int.tryParse(item.id) ?? 0)
        .toString();

String _thumbUrl(WidgetRef ref, TrackModel track) =>
    ref.read(mediaUrlsProvider).thumbnail(track.id).toString();

Color _surface(BuildContext context) => Color.alphaBlend(
  context.accent.color.withValues(alpha: TempoTokens.wash.tintMini),
  context.colors.miniBase,
);

/// Whether the player is playing, kept fresh.
class _Playing extends StatelessWidget {
  const _Playing({required this.handler, required this.builder});

  final TempoAudioHandler handler;
  final Widget Function(BuildContext context, bool playing) builder;

  @override
  Widget build(BuildContext context) => StreamBuilder<PlaybackState>(
    stream: handler.playbackState,
    initialData: handler.playbackState.valueOrNull,
    builder: (context, snap) => builder(context, snap.data?.playing ?? false),
  );
}

/// The pill: 48 high, at most 320 wide. A round 36 cover, the playing bars,
/// the title and artist on one line, and a white 36 play button.
class _Pill extends ConsumerWidget {
  const _Pill({
    super.key,
    required this.handler,
    required this.item,
    required this.onOpen,
  });

  final TempoAudioHandler handler;
  final MediaItem item;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    const t = TempoTokens.type;
    final artist = item.artist ?? '';
    return Container(
      key: const Key('voice-pill'),
      height: TempoTokens.size.minTouch,
      constraints: const BoxConstraints(maxWidth: 320),
      decoration: BoxDecoration(
        color: _surface(context),
        borderRadius: TempoTokens.radius.pillAll,
      ),
      // The hairline is drawn over the pill, so the controls keep all 48.
      foregroundDecoration: BoxDecoration(
        borderRadius: TempoTokens.radius.pillAll,
        border: Border.all(color: c.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Semantics(
              key: const Key('voice-pill-open'),
              container: true,
              button: true,
              label: artist.isEmpty
                  ? 'Now playing: ${item.title}'
                  : 'Now playing: ${item.title}, $artist',
              hint: 'Open the song controls',
              onTap: onOpen,
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onOpen,
                child: SizedBox(
                  height: TempoTokens.size.minTouch,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 5),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TempoCover(
                          url: _coverUrl(ref, item),
                          accent: readAccentField(item.extras?['accent']),
                          size: 36,
                          circle: true,
                        ),
                        const SizedBox(width: 10),
                        const NowPlayingBars(),
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: item.title,
                                  style: t.titleSmall.copyWith(
                                    fontSize: 14,
                                    height: 18 / 14,
                                    color: c.text,
                                  ),
                                ),
                                if (artist.isNotEmpty)
                                  TextSpan(
                                    text: '  $artist',
                                    style: t.bodySmall.copyWith(
                                      color: c.onWashMuted,
                                    ),
                                  ),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          _Playing(
            handler: handler,
            builder: (context, playing) => _PlayButton(
              key: const Key('voice-pill-play'),
              playing: playing,
              size: 36,
              icon: 22,
              onPressed: playing ? handler.pause : handler.play,
            ),
          ),
        ],
      ),
    );
  }
}

/// The white circle with a dark glyph, inside a target of at least 48.
class _PlayButton extends StatelessWidget {
  const _PlayButton({
    super.key,
    required this.playing,
    required this.size,
    required this.icon,
    required this.onPressed,
  });

  final bool playing;
  final double size;
  final double icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      label: playing ? 'Pause' : 'Play',
      onTap: onPressed,
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: math.max(TempoTokens.size.minTouch, size),
        child: Center(
          child: Material(
            color: c.white,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              child: SizedBox.square(
                dimension: size,
                child: Icon(
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  color: c.onAccentDark,
                  size: icon,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A plain glyph in a 48 target.
class _Control extends StatelessWidget {
  const _Control({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.size = 28,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    onTap: onPressed,
    excludeSemantics: true,
    child: SizedBox.square(
      dimension: TempoTokens.size.minTouch,
      child: Material(
        type: MaterialType.transparency,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: Icon(icon, size: size, color: context.colors.text),
        ),
      ),
    ),
  );
}

/// The Now playing card: a 72 cover, the title, the progress with times,
/// replay, previous, play, next and the queue, and what plays next.
class _NowPlayingCard extends ConsumerWidget {
  const _NowPlayingCard({required this.handler, required this.onOpenQueue});

  final TempoAudioHandler handler;
  final VoidCallback onOpenQueue;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    const t = TempoTokens.type;
    return Material(
      type: MaterialType.transparency,
      child: DecoratedBox(
        key: const Key('voice-now-playing'),
        decoration: BoxDecoration(
          color: _surface(context),
          borderRadius: TempoTokens.radius.heroAll,
          border: Border.all(color: c.hairline),
          boxShadow: const [
            BoxShadow(
              color: Color(0x40000000),
              blurRadius: 28,
              offset: Offset(0, 6),
            ),
          ],
        ),
        child: StreamBuilder<MediaItem?>(
          stream: handler.mediaItem,
          initialData: handler.mediaItem.valueOrNull,
          builder: (context, snap) {
            final item = snap.data;
            if (item == null) return const SizedBox.shrink();
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      TempoCover(
                        url: _coverUrl(ref, item),
                        accent: readAccentField(item.extras?['accent']),
                        size: 72,
                        radius: TempoTokens.radius.thumbAll,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const NowPlayingBars(),
                                const SizedBox(width: 8),
                                Text(
                                  'NOW PLAYING',
                                  style: t.label.copyWith(color: c.onWashMuted),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.titleMedium.copyWith(color: c.text),
                            ),
                            if ((item.artist ?? '').isNotEmpty)
                              Text(
                                item.artist!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: t.bodySmall.copyWith(
                                  color: c.onWashMuted,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _Progress(handler: handler, item: item),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _Control(
                        key: const Key('voice-now-replay'),
                        icon: Icons.replay_rounded,
                        label: 'Play from the start',
                        size: 24,
                        onPressed: () => handler.seek(Duration.zero),
                      ),
                      const SizedBox(width: 4),
                      _Control(
                        key: const Key('voice-now-previous'),
                        icon: Icons.skip_previous_rounded,
                        label: 'Previous',
                        size: 32,
                        onPressed: handler.skipToPrevious,
                      ),
                      const SizedBox(width: 8),
                      _Playing(
                        handler: handler,
                        builder: (context, playing) => _PlayButton(
                          key: const Key('voice-now-play'),
                          playing: playing,
                          size: 56,
                          icon: 32,
                          onPressed: playing ? handler.pause : handler.play,
                        ),
                      ),
                      const SizedBox(width: 8),
                      _Control(
                        key: const Key('voice-now-next'),
                        icon: Icons.skip_next_rounded,
                        label: 'Next',
                        size: 32,
                        onPressed: handler.skipToNext,
                      ),
                      const SizedBox(width: 4),
                      _Control(
                        key: const Key('voice-now-queue'),
                        icon: Icons.queue_music_rounded,
                        label: 'Queue',
                        size: 24,
                        onPressed: onOpenQueue,
                      ),
                    ],
                  ),
                  _NextRow(handler: handler, onOpenQueue: onOpenQueue),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The times either side of a line that fills as the song plays.
class _Progress extends StatelessWidget {
  const _Progress({required this.handler, required this.item});

  final TempoAudioHandler handler;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    final time = t.numeral.copyWith(fontSize: 11, color: c.onWashMuted);
    return StreamBuilder<Duration>(
      stream: handler.player.positionStream,
      builder: (context, snap) {
        final position = snap.data ?? Duration.zero;
        final duration =
            handler.player.duration ?? item.duration ?? Duration.zero;
        final progress = duration.inMilliseconds > 0
            ? (position.inMilliseconds / duration.inMilliseconds).clamp(
                0.0,
                1.0,
              )
            : 0.0;
        return Row(
          children: [
            Text(clockLabel(position), style: time),
            const SizedBox(width: 10),
            Expanded(
              child: ClipRRect(
                borderRadius: TempoTokens.radius.pillAll,
                child: SizedBox(
                  key: const Key('voice-now-progress'),
                  height: 4,
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: c.outline),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FractionallySizedBox(
                        widthFactor: progress,
                        child: DecoratedBox(
                          key: const Key('voice-now-progress-fill'),
                          decoration: BoxDecoration(color: c.white),
                          child: const SizedBox(height: 4),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(clockLabel(duration), style: time),
          ],
        );
      },
    );
  }
}

/// What plays next, and how many songs wait after this one. A tap opens the
/// queue.
class _NextRow extends ConsumerWidget {
  const _NextRow({required this.handler, required this.onOpenQueue});

  final TempoAudioHandler handler;
  final VoidCallback onOpenQueue;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    const t = TempoTokens.type;
    return StreamBuilder<LoopMode>(
      stream: handler.player.loopModeStream,
      builder: (context, loopSnap) {
        final next = handler.nextEntry(loopSnap.data ?? LoopMode.off)?.track;
        if (next == null) return const SizedBox.shrink();
        final queued = handler.upcomingEntries.length;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(height: 1, color: c.hairline),
            Semantics(
              key: const Key('voice-now-next-row'),
              button: true,
              label: 'Next: ${next.title}, $queued queued. Open the queue',
              onTap: onOpenQueue,
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onOpenQueue,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: TempoTokens.size.minTouch,
                  ),
                  child: Row(
                    children: [
                      TempoCover(
                        url: _thumbUrl(ref, next),
                        accent: next.accent,
                        size: 28,
                        radius: BorderRadius.circular(8),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: 'Next  ',
                                style: t.bodySmall.copyWith(
                                  color: c.onWashMuted,
                                ),
                              ),
                              TextSpan(
                                text: next.title,
                                style: t.bodySmall.copyWith(
                                  color: c.text,
                                  fontWeight: FontWeight.w600,
                                  fontVariations: const [
                                    FontVariation('wght', 600),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        '$queued queued',
                        style: t.caption.copyWith(color: c.onWashMuted),
                      ),
                      Icon(
                        Icons.keyboard_arrow_up_rounded,
                        size: 20,
                        color: c.onWashMuted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
