import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/full_player.dart';

/// The card above the nav bar: what is playing, play or pause, next, and a
/// thin progress line. It takes the accent of the song. Tap it for the full
/// player.
class MiniPlayer extends ConsumerWidget {
  const MiniPlayer({super.key, this.onAsk});

  /// Called once the full player has closed because Ask was tapped in it.
  final VoidCallback? onAsk;

  Future<void> _openPlayer(BuildContext context) async {
    final exit = await showModalBottomSheet<PlayerExit>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      // On its side the player fills the screen, square cornered, instead
      // of a narrow sheet.
      constraints: context.landscape ? const BoxConstraints() : null,
      shape: context.landscape ? const RoundedRectangleBorder() : null,
      builder: (_) => const FullPlayer(),
    );
    if (exit == PlayerExit.ask) onAsk?.call();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final handler = ref.read(audioHandlerProvider);
    final thumbnails = ref.watch(mediaUrlsProvider);
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    const z = TempoTokens.size;
    final c = context.colors;

    return StreamBuilder<MediaItem?>(
      stream: handler.mediaItem,
      initialData: handler.mediaItem.valueOrNull,
      builder: (context, snap) {
        final item = snap.data;
        if (item == null) return const SizedBox.shrink();
        final accent = context.accent.color;

        return Padding(
          padding: EdgeInsets.symmetric(horizontal: sp.sm, vertical: sp.xxs),
          child: Semantics(
            container: true,
            label: 'Now playing: ${item.title}, ${item.artist ?? ''}',
            child: GestureDetector(
              onTap: () => _openPlayer(context),
              child: ClipRRect(
                borderRadius: TempoTokens.radius.cardAll,
                child: DecoratedBox(
                  key: const Key('mini-card'),
                  decoration: BoxDecoration(
                    color: Color.alphaBlend(
                      accent.withValues(alpha: TempoTokens.wash.tintMini),
                      c.miniBase,
                    ),
                    borderRadius: TempoTokens.radius.cardAll,
                  ),
                  child: Stack(
                    children: [
                      Padding(
                        padding: EdgeInsets.only(
                          left: sp.xs + sp.xxs,
                          top: sp.xs,
                          right: sp.xs,
                          bottom: sp.xs + sp.xxs,
                        ),
                        child: Row(
                          children: [
                            TempoCover(
                              url:
                                  (item.extras?['thumbUrl'] as String?) ??
                                  thumbnails
                                      .thumbnail(int.tryParse(item.id) ?? 0)
                                      .toString(),
                              accent: readAccentField(item.extras?['accent']),
                              size: z.miniCover,
                              radius: TempoTokens.radius.thumbAll,
                            ),
                            SizedBox(width: sp.sm),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: t.titleSmall.copyWith(color: c.text),
                                  ),
                                  Text(
                                    item.artist ?? '',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: t.bodySmall.copyWith(
                                      color: c.onWashMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            StreamBuilder<PlaybackState>(
                              stream: handler.playbackState,
                              builder: (context, snap) {
                                final playing = snap.data?.playing ?? false;
                                return Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _PlayPause(
                                      playing: playing,
                                      onPressed: playing
                                          ? handler.pause
                                          : handler.play,
                                    ),
                                    IconButton(
                                      tooltip: 'Next',
                                      icon: const Icon(Icons.skip_next_rounded),
                                      iconSize: z.iconMedium,
                                      color: c.text,
                                      onPressed: handler.skipToNext,
                                    ),
                                  ],
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                      Positioned(
                        left: sp.md + sp.xxs,
                        right: sp.md + sp.xxs,
                        bottom: 0,
                        child: RepaintBoundary(
                          child: _Progress(handler: handler),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The white circle with a dark glyph, inside a 48 dp touch target.
class _PlayPause extends StatelessWidget {
  const _PlayPause({required this.playing, required this.onPressed});

  final bool playing;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      label: playing ? 'Pause' : 'Play',
      excludeSemantics: true,
      onTap: onPressed,
      child: SizedBox.square(
        key: const Key('mini-play'),
        dimension: TempoTokens.size.minTouch,
        child: Center(
          child: Material(
            color: c.white,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              child: SizedBox.square(
                dimension: TempoTokens.size.miniPlayButton,
                child: Icon(
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  color: c.onAccentDark,
                  size: TempoTokens.size.icon,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.handler});

  final TempoAudioHandler handler;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return StreamBuilder<Duration>(
      stream: handler.player.positionStream,
      builder: (context, snap) {
        final position = snap.data ?? Duration.zero;
        final duration = handler.player.duration ?? Duration.zero;
        final progress = duration.inMilliseconds > 0
            ? (position.inMilliseconds / duration.inMilliseconds).clamp(
                0.0,
                1.0,
              )
            : 0.0;
        final line = TempoTokens.size.miniProgress;
        return ClipRRect(
          borderRadius: TempoTokens.radius.pillAll,
          child: SizedBox(
            key: const Key('mini-progress'),
            height: line,
            child: DecoratedBox(
              decoration: BoxDecoration(color: c.outline),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FractionallySizedBox(
                  widthFactor: progress,
                  child: SizedBox(
                    height: line,
                    child: DecoratedBox(
                      key: const Key('mini-progress-fill'),
                      decoration: BoxDecoration(color: c.white),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
