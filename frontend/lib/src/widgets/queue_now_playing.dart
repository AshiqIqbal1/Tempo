import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/track_row.dart';

/// The playing song of the Queue sheet: a tinted card with the cover, the
/// title in the accent, the equalizer bars with the artist, a round Pause or
/// Play and a Next button, and a thin progress line along the bottom edge.
/// The sheet draws the "Now playing" label above it. Tapping the card does
/// nothing; the buttons are the only controls.
class QueueNowPlaying extends StatelessWidget {
  const QueueNowPlaying({
    super.key,
    required this.handler,
    required this.track,
    required this.coverUrl,
  });

  final TempoAudioHandler handler;
  final TrackModel track;
  final String coverUrl;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    const z = TempoTokens.size;
    final c = context.colors;
    final accent = context.accent.color;

    return Padding(
      key: const Key('queue-now-playing'),
      padding: EdgeInsets.symmetric(horizontal: sp.sm, vertical: sp.xxs),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Color.alphaBlend(
            accent.withValues(alpha: TempoTokens.wash.tintSoft),
            c.surface1,
          ),
          borderRadius: TempoTokens.radius.cardAll,
        ),
        child: Stack(
          children: [
            // The row's height is a floor, so large text grows the card.
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: z.rowHeight),
              child: Padding(
                padding: EdgeInsets.only(
                  left: z.gutter,
                  top: sp.xxs,
                  right: sp.xs,
                  bottom: sp.xxs,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        container: true,
                        selected: true,
                        label: '${track.title}, ${track.artist}',
                        excludeSemantics: true,
                        child: Row(
                          children: [
                            TempoCover(
                              url: coverUrl,
                              accent: track.accent,
                              size: z.rowCover,
                            ),
                            SizedBox(width: sp.sm),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    track.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: t.titleSmall.copyWith(color: accent),
                                  ),
                                  Row(
                                    children: [
                                      const NowPlayingBars(),
                                      SizedBox(width: sp.xs),
                                      Expanded(
                                        child: Text(
                                          track.artist,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: t.bodySmall.copyWith(
                                            color: c.textSecondary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(width: sp.xs),
                    StreamBuilder<PlaybackState>(
                      stream: handler.playbackState,
                      initialData: handler.playbackState.valueOrNull,
                      builder: (context, snap) {
                        final playing = snap.data?.playing ?? false;
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _PlayPause(
                              playing: playing,
                              onPressed: playing ? handler.pause : handler.play,
                            ),
                            // The label is set here because the tooltip
                            // alone is not read as the button's name.
                            Semantics(
                              button: true,
                              label: 'Next',
                              excludeSemantics: true,
                              onTap: handler.skipToNext,
                              child: IconButton(
                                key: const Key('queue-now-next'),
                                tooltip: 'Next',
                                icon: const Icon(Icons.skip_next_rounded),
                                iconSize: z.iconMedium,
                                color: c.text,
                                onPressed: handler.skipToNext,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              left: sp.md + sp.xxs,
              right: sp.md + sp.xxs,
              bottom: 0,
              child: RepaintBoundary(child: _Progress(handler: handler)),
            ),
          ],
        ),
      ),
    );
  }
}

/// The white circle with a dark glyph, inside a 48 dp touch target. Same
/// look as the mini player's.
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
        key: const Key('queue-now-pause'),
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

/// The line along the card's bottom edge: where the song is. Display only,
/// the full player is where you seek. It fills with the accent, not white,
/// so it stays visible on the tinted card.
class _Progress extends StatelessWidget {
  const _Progress({required this.handler});

  final TempoAudioHandler handler;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accent = context.accent.color;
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
            key: const Key('queue-now-progress'),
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
                      key: const Key('queue-now-progress-fill'),
                      decoration: BoxDecoration(color: accent),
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
