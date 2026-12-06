import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/media_urls.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/queue_ask.dart';
import 'package:tempo/src/widgets/queue_now_playing.dart';
import 'package:tempo/src/widgets/queue_row.dart';
import 'package:tempo/src/widgets/queue_time.dart';
import 'package:tempo/src/widgets/queue_tools.dart';
import 'package:tempo/src/widgets/sheet_handle.dart';
import 'package:tempo/src/widgets/wash.dart';
import 'package:just_audio/just_audio.dart';

/// The queue: what is playing and what comes next. Shuffle, repeat and clear
/// sit under the title, the playing song has its own pause and next, and each
/// song shows its length. Tap a song to jump to it, tap its X or swipe it away
/// to take it out of the queue.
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
          // The wash is a rectangle, so it is cut to the sheet's rounded top.
          child: ClipRRect(
            borderRadius: TempoTokens.radius.sheetTop,
            child: AccentWash.header(
              key: const Key('queue-wash'),
              height: TempoTokens.size.queueWashHeight,
              strength: TempoTokens.wash.soft,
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
                      return _content(
                        context,
                        handler,
                        thumbnails,
                        loopSnap.data ?? LoopMode.off,
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    TempoAudioHandler handler,
    MediaUrls thumbnails,
    LoopMode loop,
  ) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;
    final current = _current;
    final upcoming = _upcoming;
    // What actually plays next. Repeat one replays the current song and
    // repeat all wraps to the start, so it may not be the first upcoming row.
    final currentIndex = _currentIndex;
    final next = nextToPlay(
      loop,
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
    // Left out when any upcoming song has no length, rather than adding up
    // a total that is too small.
    final total = queueMinutesLabel([for (final e in upcoming) e.track]);
    final countLabel = total == null
        ? '${upcoming.length} upcoming'
        : '${upcoming.length} upcoming \u00b7 $total';
    // The songs the assistant is told about when asked for more.
    final askAbout = [
      for (final e in upcoming) e.track,
      if (upcoming.isEmpty && next != null) next.track,
    ];
    final title = Padding(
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
          Text(countLabel, style: t.bodySmall.copyWith(color: c.textSecondary)),
        ],
      ),
    );
    final top = <Widget>[
      title,
      // With nothing playing and nothing queued there is nothing to act on.
      if (current != null || next != null) QueueTools(handler: handler),
      if (current != null) ...[
        _SectionLabel('Now playing'),
        QueueNowPlaying(
          handler: handler,
          track: current,
          coverUrl: thumbnails.thumbnailFor(current).toString(),
        ),
      ],
    ];
    final nextUp = <Widget>[
      _SectionLabel('Next up', trailing: upcoming.isEmpty ? null : total),
      Expanded(
        child: next == null
            ? Center(
                child: Text(
                  'Nothing up next',
                  style: t.body.copyWith(color: c.textSecondary),
                ),
              )
            : ListView(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.paddingOf(context).bottom + sp.md,
                ),
                children: [
                  if (!nextIsListed)
                    QueueRow(
                      track: next.track,
                      thumbnailUrl: thumbnails
                          .thumbnailFor(next.track)
                          .toString(),
                      highlight: true,
                      onTap: () {
                        handler.skipToIndex(next.index);
                        Navigator.pop(context);
                      },
                    ),
                  for (final entry in upcoming)
                    QueueRow(
                      track: entry.track,
                      thumbnailUrl: thumbnails
                          .thumbnailFor(entry.track)
                          .toString(),
                      highlight: nextIsListed && entry == upcoming.first,
                      onTap: () {
                        handler.skipToIndex(entry.index);
                        Navigator.pop(context);
                      },
                      onRemove: () => _remove(handler, entry),
                    ),
                  QueueAskCard(tracks: askAbout),
                ],
              ),
      ),
    ];

    if (context.landscape) {
      // On its side the sheet is short: the title, the tools and the playing
      // song in a pane of their own, the songs up next beside them.
      return SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            const SheetHandle(),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) => Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      key: const Key('queue-side-pane'),
                      width: math.min(
                        box.maxWidth * TempoTokens.size.sidePaneFraction,
                        TempoTokens.size.sidePaneMaxWidth,
                      ),
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: top,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: nextUp,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Center(child: SheetHandle()),
        ...top,
        ...nextUp,
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text, {this.trailing});

  final String text;

  /// Small text at the right end of the label, such as the total time.
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final secondary = context.colors.textSecondary;
    final trailing = this.trailing;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        TempoTokens.size.gutter,
        TempoTokens.space.sm,
        TempoTokens.size.gutter,
        TempoTokens.space.xxs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TempoTokens.type.label.copyWith(color: secondary),
            ),
          ),
          if (trailing != null)
            Text(
              trailing,
              style: TempoTokens.type.bodySmall.copyWith(color: secondary),
            ),
        ],
      ),
    );
  }
}
