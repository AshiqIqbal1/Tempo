import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/audio/handler.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/sheet_handle.dart';
import 'package:frontend/src/widgets/track_row.dart';
import 'package:just_audio/just_audio.dart';

/// The queue: what is playing and what comes next. Tap a song to jump to it,
/// swipe it away to take it out of the queue.
class QueueSheet extends ConsumerStatefulWidget {
  const QueueSheet({super.key});

  @override
  ConsumerState<QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends ConsumerState<QueueSheet> {
  /// Removals made from this sheet whose player update has not landed yet.
  /// The player reports positions a moment after a removal, so while any is
  /// in flight this sheet keeps its own positions, which move with each swipe.
  int _inFlight = 0;
  TrackModel? _current;
  int? _currentIndex;
  List<QueueEntry> _upcoming = const [];

  /// The first song in play order, which repeat all wraps back to.
  QueueEntry? _first;

  /// Takes the handler's queue whenever no removal from this sheet is pending.
  void _sync(TempoAudioHandler handler) {
    if (_inFlight > 0) return;
    _current = handler.currentTrack;
    _currentIndex = handler.currentIndex;
    _upcoming = handler.upcomingEntries;
    _first = handler.firstEntry;
  }

  void _remove(TempoAudioHandler handler, QueueEntry entry) {
    if (!_upcoming.any((e) => identical(e, entry))) return;
    final at = entry.index;
    setState(() {
      _inFlight++;
      _upcoming = [
        for (final e in _upcoming)
          if (!identical(e, entry))
            if (e.index > at) QueueEntry(e.index - 1, e.track) else e,
      ];
      final first = _first;
      if (first != null && first.index == at) {
        _first = _upcoming.isEmpty ? null : _upcoming.first;
      } else if (first != null && first.index > at) {
        _first = QueueEntry(first.index - 1, first.track);
      }
    });
    handler.removeFromQueue(at).whenComplete(() {
      if (mounted) setState(() => _inFlight--);
    });
  }

  @override
  Widget build(BuildContext context) {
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
              builder: (context, _) => StreamBuilder<LoopMode>(
                stream: handler.player.loopModeStream,
                builder: (context, loopSnap) {
                  _sync(handler);
                  final current = _current;
                  final upcoming = _upcoming;
                  // What actually plays next. Repeat one replays the current
                  // song and repeat all wraps to the start, so it may not be
                  // the first upcoming row.
                  final currentIndex = _currentIndex;
                  final next = nextToPlay(
                    loopSnap.data ?? LoopMode.off,
                    current == null || currentIndex == null
                        ? null
                        : QueueEntry(currentIndex, current),
                    upcoming,
                    _first,
                  );
                  final nextIsListed =
                      next != null &&
                      upcoming.isNotEmpty &&
                      upcoming.first.index == next.index;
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
                              style: t.bodySmall.copyWith(
                                color: c.textSecondary,
                              ),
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
                        child: next == null
                            ? Center(
                                child: Text(
                                  'Nothing up next',
                                  style: t.body.copyWith(
                                    color: c.textSecondary,
                                  ),
                                ),
                              )
                            : ListView(
                                children: [
                                  if (!nextIsListed)
                                    _QueueRow(
                                      track: next.track,
                                      thumbnailUrl: thumbnails
                                          .thumbnail(next.track.id)
                                          .toString(),
                                      highlight: true,
                                      onTap: () {
                                        handler.skipToIndex(next.index);
                                        Navigator.pop(context);
                                      },
                                    ),
                                  for (final entry in upcoming)
                                    _QueueRow(
                                      track: entry.track,
                                      thumbnailUrl: thumbnails
                                          .thumbnail(entry.track.id)
                                          .toString(),
                                      highlight:
                                          nextIsListed &&
                                          entry == upcoming.first,
                                      onTap: () {
                                        handler.skipToIndex(entry.index);
                                        Navigator.pop(context);
                                      },
                                      onRemove: () => _remove(handler, entry),
                                    ),
                                ],
                              ),
                      ),
                    ],
                  );
                },
              ),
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
    this.onRemove,
    this.highlight = false,
  });

  final TrackModel track;
  final String thumbnailUrl;
  final VoidCallback onTap;

  /// Null for a row that repeats a song already in the queue, which cannot
  /// be swiped away.
  final VoidCallback? onRemove;

  /// Marks the song that plays next.
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget row = TrackRow(
      title: track.title,
      subtitle: track.artist,
      coverUrl: thumbnailUrl,
      coverAccent: track.accent,
      trailing: Icon(Icons.drag_indicator_rounded, color: c.textTertiary),
      onTap: onTap,
    );
    if (highlight) {
      row = Padding(
        padding: EdgeInsets.symmetric(
          horizontal: TempoTokens.space.sm,
          vertical: TempoTokens.space.xxs,
        ),
        child: DecoratedBox(
          key: const Key('queue-next-highlight'),
          decoration: BoxDecoration(
            color: Color.alphaBlend(
              context.accent.color.withValues(alpha: TempoTokens.wash.tintSoft),
              c.surface1,
            ),
            borderRadius: TempoTokens.radius.cardAll,
          ),
          child: row,
        ),
      );
    }
    if (onRemove == null) return row;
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
      onDismissed: (_) => onRemove!(),
      child: row,
    );
  }
}
