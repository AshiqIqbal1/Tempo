import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/sheet_handle.dart';
import 'package:frontend/src/widgets/track_row.dart';

/// The queue: what is playing and what comes next. Tap a song to jump to it,
/// swipe it away to take it out of the queue.
class QueueSheet extends ConsumerWidget {
  const QueueSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final handler = ref.read(audioHandlerProvider);
    final thumbnails = ref.watch(mediaUrlsProvider);
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;
    final height =
        MediaQuery.of(context).size.height *
        TempoTokens.size.queueSheetFraction;

    return Material(
      type: MaterialType.transparency,
      child: SizedBox(
        height: height,
        child: DecoratedBox(
          key: const Key('queue-sheet'),
          decoration: BoxDecoration(
            color: c.surface1,
            borderRadius: TempoTokens.radius.sheetTop,
          ),
          child: StreamBuilder<MediaItem?>(
            stream: handler.mediaItem,
            initialData: handler.mediaItem.valueOrNull,
            builder: (context, _) => StreamBuilder<List<MediaItem>>(
              stream: handler.queue,
              initialData: handler.queue.valueOrNull,
              builder: (context, _) {
                final current = handler.currentTrack;
                final upcoming = handler.upcomingEntries;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Center(child: SheetHandle()),
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        TempoTokens.size.gutter,
                        sp.sm,
                        TempoTokens.size.gutter,
                        sp.xs,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              header: true,
                              child: Text(
                                'Queue',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: t.titleMedium.copyWith(color: c.text),
                              ),
                            ),
                          ),
                          Text(
                            '${upcoming.length} upcoming',
                            style: t.bodySmall.copyWith(color: c.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    if (current != null) ...[
                      _SectionLabel('Now playing'),
                      Padding(
                        key: const Key('queue-now-playing'),
                        padding: EdgeInsets.symmetric(
                          horizontal: sp.sm,
                          vertical: sp.xxs,
                        ),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Color.alphaBlend(
                              context.accent.color.withValues(
                                alpha: TempoTokens.wash.tintSoft,
                              ),
                              c.surface1,
                            ),
                            borderRadius: TempoTokens.radius.cardAll,
                          ),
                          child: TrackRow(
                            title: current.title,
                            subtitle: current.artist,
                            coverUrl: thumbnails
                                .thumbnail(current.id)
                                .toString(),
                            coverAccent: current.accent,
                            playing: true,
                          ),
                        ),
                      ),
                    ],
                    _SectionLabel('Next up'),
                    Expanded(
                      child: upcoming.isEmpty
                          ? Center(
                              child: Text(
                                'Nothing up next',
                                style: t.body.copyWith(color: c.textSecondary),
                              ),
                            )
                          : ListView.builder(
                              itemCount: upcoming.length,
                              itemBuilder: (context, index) {
                                final track = upcoming[index].track;
                                final queueIndex = upcoming[index].index;
                                return _QueueRow(
                                  track: track,
                                  thumbnailUrl: thumbnails
                                      .thumbnail(track.id)
                                      .toString(),
                                  onTap: () {
                                    handler.skipToIndex(queueIndex);
                                    Navigator.pop(context);
                                  },
                                  onRemove: () =>
                                      handler.removeFromQueue(queueIndex),
                                );
                              },
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        TempoTokens.size.gutter,
        TempoTokens.space.sm,
        TempoTokens.size.gutter,
        TempoTokens.space.xxs,
      ),
      child: Text(
        text.toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TempoTokens.type.label.copyWith(
          color: context.colors.textSecondary,
        ),
      ),
    );
  }
}

class _QueueRow extends StatelessWidget {
  const _QueueRow({
    required this.track,
    required this.thumbnailUrl,
    required this.onTap,
    required this.onRemove,
  });

  final TrackModel track;
  final String thumbnailUrl;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Dismissible(
      key: ValueKey('queue_${track.id}'),
      direction: DismissDirection.endToStart,
      background: ColoredBox(
        key: const Key('queue-remove-bg'),
        color: c.danger,
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Padding(
            padding: EdgeInsets.only(right: TempoTokens.size.gutter),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.delete_rounded, color: c.onAccentDark),
                SizedBox(width: TempoTokens.space.xs),
                Text(
                  'Remove',
                  style: TempoTokens.type.chip.copyWith(color: c.onAccentDark),
                ),
              ],
            ),
          ),
        ),
      ),
      onDismissed: (_) => onRemove(),
      child: TrackRow(
        title: track.title,
        subtitle: track.artist,
        coverUrl: thumbnailUrl,
        coverAccent: track.accent,
        trailing: Icon(Icons.drag_indicator_rounded, color: c.textTertiary),
        onTap: onTap,
      ),
    );
  }
}
