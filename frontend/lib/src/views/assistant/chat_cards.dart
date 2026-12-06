import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/card_groups.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_card_parts.dart';
import 'package:tempo/src/widgets/format.dart';

export 'package:tempo/src/views/assistant/chat_draft_card.dart'
    show DraftCardTile;

typedef PlayCards = void Function(List<AssistantCard> cards, int index);

// The board's own sizes for the cards under a reply.
const double _albumWidth = 112;
const double _albumCover = 96;
const double _albumRadius = 18;
const double _albumGap = 10;
const double _rowCover = 48;
const double _rowPlay = 44;
const double _listRadius = 18;

/// The songs a reply found: albums in a row, a card of songs, then Play all
/// and Shuffle. Tracks from one album show as an album card. Every play
/// button, and a tap anywhere on a row or an album, plays.
class CardsBlockView extends StatelessWidget {
  const CardsBlockView({super.key, required this.block, required this.onPlay});

  final CardsBlock block;
  final PlayCards onPlay;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final items = block.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final groups = groupCards(items);
    final albums = [
      for (final g in groups)
        if (g.isAlbum) g,
    ];
    final songs = [
      for (final g in groups)
        if (!g.isAlbum) g,
    ];
    final more = block.total > items.length;
    return Padding(
      padding: EdgeInsets.only(top: sp.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (albums.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < albums.length; i++) ...[
                    if (i > 0) const SizedBox(width: _albumGap),
                    AlbumCardTile(
                      key: Key('album-card-${albums[i].start}'),
                      group: albums[i],
                      onTap: () => onPlay(albums[i].items, 0),
                    ),
                  ],
                ],
              ),
            ),
          if (songs.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: albums.isEmpty ? 0 : sp.xs),
              child: Material(
                color: c.surface2,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(_listRadius),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (final g in songs)
                      TrackCardTile(
                        key: Key('track-card-${g.items.first.id}'),
                        card: g.items.first,
                        onTap: () => onPlay(items, g.start),
                      ),
                  ],
                ),
              ),
            ),
          if (more)
            Padding(
              padding: EdgeInsets.only(top: sp.xs, left: sp.xs),
              child: Text(
                'Showing ${items.length} of ${block.total}',
                style: t.caption.copyWith(color: c.textSecondary),
              ),
            ),
          Padding(
            padding: EdgeInsets.only(top: sp.xs),
            child: Wrap(
              spacing: sp.xs,
              runSpacing: sp.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                CardPill(
                  key: const Key('cards-play-all'),
                  kind: PillKind.solid,
                  icon: Icons.play_arrow_rounded,
                  label: 'Play all',
                  onTap: () => onPlay(items, 0),
                ),
                if (items.length > 1)
                  CardPill(
                    key: const Key('cards-shuffle'),
                    icon: Icons.shuffle_rounded,
                    label: 'Shuffle',
                    onTap: () => onPlay([...items]..shuffle(), 0),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One song in a card of songs: cover, title, artist and album, and a round
/// play button. The whole row plays it, and what follows it in the reply.
class TrackCardTile extends StatelessWidget {
  const TrackCardTile({
    super.key,
    required this.card,
    required this.onTap,
    this.coverSize = _rowCover,
  });

  final AssistantCard card;
  final VoidCallback onTap;

  /// The cover's side. The board draws 48 for songs and 44 for the closest
  /// matches.
  final double coverSize;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    return Semantics(
      button: true,
      label: 'Play ${card.title} by ${card.artist}',
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 5, 10, 5),
          child: Row(
            children: [
              CardCover(trackId: card.id, size: coverSize),
              SizedBox(width: sp.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      card.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.titleSmall.copyWith(color: c.text, fontSize: 15),
                    ),
                    Text(
                      '${card.artist} · ${card.album}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodySmall.copyWith(color: c.textSecondary),
                    ),
                  ],
                ),
              ),
              SizedBox(width: sp.sm),
              RoundPlayButton(
                key: Key('track-play-${card.id}'),
                size: _rowPlay,
                background: c.surface3,
                iconColor: c.text,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tracks of one album gathered into one card: a cover with a round play
/// button on it, the album's name, and its year and song count.
class AlbumCardTile extends StatelessWidget {
  const AlbumCardTile({super.key, required this.group, required this.onTap});

  final CardGroup group;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    final accent = context.accent;
    final songs = countLabel(group.items.length, 'song');
    final year = group.items
        .map((card) => card.year)
        .firstWhere((y) => y != null, orElse: () => null);
    return Semantics(
      button: true,
      label:
          'Play the album ${group.album} by ${group.artist}, '
          '$songs',
      excludeSemantics: true,
      onTap: onTap,
      child: SizedBox(
        width: _albumWidth,
        child: Material(
          color: c.surface2,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_albumRadius),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Stack(
                    children: [
                      CardCover(
                        trackId: group.items.first.id,
                        size: _albumCover,
                        radius: TempoTokens.radius.thumb,
                      ),
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: RoundPlayButton(
                          key: Key('album-play-${group.start}'),
                          background: accent.color,
                          iconColor: accent.onColor,
                          lifted: true,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    group.album,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.titleSmall.copyWith(color: c.text, fontSize: 14),
                  ),
                  Text(
                    year == null ? songs : '$year · $songs',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodySmall.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What the assistant did to the player, one chip each, for a reply that did
/// not start any music (a start has its Undo inside [NowPlayingCard]). The
/// latest can be undone.
class ActionNotesView extends StatelessWidget {
  const ActionNotesView({
    super.key,
    required this.notes,
    required this.undoableId,
    required this.onUndo,
  });

  final List<ActionNote> notes;
  final String? undoableId;
  final void Function(String actionId) onUndo;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    if (notes.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: sp.xs),
      child: Wrap(
        spacing: sp.xs,
        runSpacing: sp.xxs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final note in notes)
            DecoratedBox(
              decoration: BoxDecoration(
                color: c.surface2,
                borderRadius: TempoTokens.radius.pillAll,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: cardTapSize),
                child: Padding(
                  padding: EdgeInsets.only(
                    left: sp.sm,
                    right: (note.actionId == undoableId && !note.undone)
                        ? sp.xxs
                        : sp.sm,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        note.ok
                            ? Icons.check_rounded
                            : Icons.error_outline_rounded,
                        size: TempoTokens.size.iconSmall,
                        color: note.ok ? context.accent.color : c.warn,
                      ),
                      SizedBox(width: sp.xxs),
                      Flexible(
                        child: Text(
                          note.undone ? 'Undone' : note.label,
                          style: t.chip.copyWith(color: c.textSecondary),
                        ),
                      ),
                      if (note.actionId == undoableId && !note.undone)
                        TextButton(
                          key: const Key('assistant-undo'),
                          onPressed: () => onUndo(note.actionId),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, cardTapSize),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text('Undo'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The accent's weight in the Now playing card, mixed into surface 1.
const double _nowPlayingTint = 0.38;

/// The Now playing card: the song that started, with what was done to the
/// queue and Undo inside it. [block] holds what started; [notes] are the
/// reply's action notes, whose latest one with words is the card's footer.
///
/// The progress line and the pause button are live only while this card's
/// song is the one playing; for an older card the round button plays its
/// songs again.
class NowPlayingCard extends ConsumerWidget {
  const NowPlayingCard({
    super.key,
    required this.block,
    required this.notes,
    required this.undoableId,
    required this.onUndo,
    required this.onPlay,
  });

  final CardsBlock block;
  final List<ActionNote> notes;
  final String? undoableId;
  final void Function(String actionId) onUndo;
  final PlayCards onPlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (block.items.isEmpty) return const SizedBox.shrink();
    final c = context.colors;
    const sp = TempoTokens.space;
    final accent = context.accent;
    final song = block.items.first;
    final handler = ref.read(audioHandlerProvider);
    final note = _latestWithWords(notes);
    final tint = Color.alphaBlend(
      accent.color.withValues(alpha: _nowPlayingTint),
      c.surface1,
    );
    return Padding(
      padding: EdgeInsets.only(top: sp.xs),
      child: DecoratedBox(
        key: const Key('now-playing-card'),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [tint, c.surface1],
          ),
          borderRadius: BorderRadius.circular(22),
        ),
        child: Padding(
          padding: EdgeInsets.all(sp.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              StreamBuilder<MediaItem?>(
                stream: handler.mediaItem,
                initialData: handler.mediaItem.valueOrNull,
                builder: (context, snap) {
                  final live = snap.data?.id == song.id.toString();
                  return _NowPlayingRow(
                    song: song,
                    handler: handler,
                    live: live,
                    onPlayAgain: () => onPlay(block.items, 0),
                  );
                },
              ),
              if (note != null)
                _NowPlayingFooter(
                  note: note,
                  canUndo: note.actionId == undoableId && !note.undone,
                  onUndo: () => onUndo(note.actionId),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static ActionNote? _latestWithWords(List<ActionNote> notes) {
    for (final note in notes.reversed) {
      if (note.label.trim().isNotEmpty) return note;
    }
    return null;
  }
}

class _NowPlayingRow extends StatelessWidget {
  const _NowPlayingRow({
    required this.song,
    required this.handler,
    required this.live,
    required this.onPlayAgain,
  });

  final AssistantCard song;
  final TempoAudioHandler handler;
  final bool live;
  final VoidCallback onPlayAgain;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    return Row(
      children: [
        CardCover(trackId: song.id, size: 64, radius: 16),
        SizedBox(width: sp.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                song.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.titleSmall.copyWith(color: c.text),
              ),
              Text(
                '${song.artist} · ${song.album}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.bodySmall.copyWith(color: c.onWashMuted),
              ),
              if (live)
                Padding(
                  padding: EdgeInsets.only(top: sp.xs),
                  child: _NowPlayingProgress(handler: handler),
                ),
            ],
          ),
        ),
        SizedBox(width: sp.sm),
        if (live)
          StreamBuilder<PlaybackState>(
            stream: handler.playbackState,
            initialData: handler.playbackState.valueOrNull,
            builder: (context, snap) {
              final playing = snap.data?.playing ?? false;
              return _NowPlayingButton(
                playing: playing,
                label: playing ? 'Pause' : 'Play',
                onTap: playing ? handler.pause : handler.play,
              );
            },
          )
        else
          _NowPlayingButton(
            playing: false,
            label: 'Play ${song.title} again',
            onTap: onPlayAgain,
          ),
      ],
    );
  }
}

/// The round pause or play button: a bare glyph in a 48 px target.
class _NowPlayingButton extends StatelessWidget {
  const _NowPlayingButton({
    required this.playing,
    required this.label,
    required this.onTap,
  });

  final bool playing;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const z = TempoTokens.size;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: SizedBox.square(
        key: const Key('np-play'),
        dimension: z.minTouch,
        child: Material(
          type: MaterialType.transparency,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Center(
              child: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: z.iconMedium,
                color: c.text,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A thin line that fills as the song plays, as the mini player's does.
class _NowPlayingProgress extends StatelessWidget {
  const _NowPlayingProgress({required this.handler});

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
        return ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: SizedBox(
            key: const Key('np-progress'),
            height: 4,
            child: DecoratedBox(
              decoration: BoxDecoration(color: c.white.withValues(alpha: 0.18)),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FractionallySizedBox(
                  widthFactor: progress,
                  heightFactor: 1,
                  child: DecoratedBox(
                    key: const Key('np-progress-fill'),
                    decoration: BoxDecoration(color: c.white),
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

/// Under the card's song, set apart by a hairline: a check, what was done,
/// and Undo while it can still be undone.
class _NowPlayingFooter extends StatelessWidget {
  const _NowPlayingFooter({
    required this.note,
    required this.canUndo,
    required this.onUndo,
  });

  final ActionNote note;
  final bool canUndo;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: c.white.withValues(alpha: 0.12),
              width: TempoTokens.size.hairlineWidth,
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            key: const Key('np-footer'),
            children: [
              Icon(
                note.ok ? Icons.check_rounded : Icons.error_outline_rounded,
                size: TempoTokens.size.iconSmall,
                color: note.ok ? c.text : c.warn,
              ),
              SizedBox(width: sp.xs),
              Expanded(
                child: Text(
                  note.undone ? 'Undone' : note.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodySmall.copyWith(color: c.onWash),
                ),
              ),
              if (canUndo) ...[
                SizedBox(width: sp.xs),
                CardPill(
                  key: const Key('assistant-undo'),
                  icon: Icons.undo_rounded,
                  label: 'Undo',
                  background: c.scrim.withValues(alpha: 0.28),
                  onTap: onUndo,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
