import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/card_groups.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/format.dart';

typedef PlayCards = void Function(List<AssistantCard> cards, int index);

/// The tracks under a reply: what the assistant started, or what it found.
/// Tracks from one album show as an album card. A tap plays.
class CardsBlockView extends StatelessWidget {
  const CardsBlockView({super.key, required this.block, required this.onPlay});

  final CardsBlock block;
  final PlayCards onPlay;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final groups = groupCards(block.items);
    final label = block.kind == CardsKind.played ? 'Now playing' : 'Found';
    final more = block.total > block.items.length;
    return Padding(
      padding: EdgeInsets.only(top: sp.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: sp.xxs),
            child: Semantics(
              header: true,
              child: Text(
                label,
                style: t.label.copyWith(color: c.textSecondary),
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: c.surface2,
              borderRadius: TempoTokens.radius.cardAll,
            ),
            child: ClipRRect(
              borderRadius: TempoTokens.radius.cardAll,
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  children: [
                    for (var i = 0; i < groups.length; i++) ...[
                      if (i > 0)
                        Divider(
                          height: TempoTokens.size.hairlineWidth,
                          thickness: TempoTokens.size.hairlineWidth,
                          color: c.hairline,
                        ),
                      if (groups[i].isAlbum)
                        AlbumCardTile(
                          key: Key('album-card-${groups[i].start}'),
                          group: groups[i],
                          onTap: () => onPlay(groups[i].items, 0),
                        )
                      else
                        TrackCardTile(
                          key: Key('track-card-${groups[i].items.first.id}'),
                          card: groups[i].items.first,
                          onTap: () => onPlay(block.items, groups[i].start),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (more)
            Padding(
              padding: EdgeInsets.only(top: sp.xxs, left: sp.xs),
              child: Text(
                'Showing ${block.items.length} of ${block.total}',
                style: t.caption.copyWith(color: c.textTertiary),
              ),
            ),
        ],
      ),
    );
  }
}

class _CardRow extends StatelessWidget {
  const _CardRow({
    required this.coverTrackId,
    required this.lines,
    required this.trailing,
    required this.onTap,
    required this.semanticLabel,
  });

  final int coverTrackId;
  final List<Widget> lines;
  final Widget trailing;
  final VoidCallback onTap;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    return Consumer(
      builder: (context, ref, _) {
        final urls = ref.watch(mediaUrlsProvider);
        return Semantics(
          button: true,
          label: semanticLabel,
          excludeSemantics: true,
          onTap: onTap,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: TempoTokens.size.listRow),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: sp.sm,
                  vertical: sp.xs,
                ),
                child: Row(
                  children: [
                    TempoCover(
                      url: urls.thumbnail(coverTrackId).toString(),
                      size: TempoTokens.size.rowCover - 8,
                    ),
                    SizedBox(width: sp.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: lines,
                      ),
                    ),
                    SizedBox(width: sp.xs),
                    trailing,
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// One track: cover, title, artist and album, and the length.
class TrackCardTile extends StatelessWidget {
  const TrackCardTile({super.key, required this.card, required this.onTap});

  final AssistantCard card;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    final seconds = card.seconds;
    return _CardRow(
      coverTrackId: card.id,
      semanticLabel: 'Play ${card.title} by ${card.artist}',
      onTap: onTap,
      lines: [
        Text(
          card.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: t.titleSmall.copyWith(color: c.text),
        ),
        Text(
          '${card.artist} · ${card.album}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.bodySmall.copyWith(color: c.textSecondary),
        ),
      ],
      trailing: seconds == null
          ? Icon(Icons.play_arrow_rounded, color: c.textSecondary)
          : Text(
              clockLabel(Duration(seconds: seconds)),
              style: t.numeral.copyWith(color: c.textTertiary),
            ),
    );
  }
}

/// Tracks of one album gathered into one card that plays them all.
class AlbumCardTile extends StatelessWidget {
  const AlbumCardTile({super.key, required this.group, required this.onTap});

  final CardGroup group;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    return _CardRow(
      coverTrackId: group.items.first.id,
      semanticLabel:
          'Play the album ${group.album} by ${group.artist}, '
          '${countLabel(group.items.length, 'song')}',
      onTap: onTap,
      lines: [
        Text(
          group.album,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: t.titleSmall.copyWith(color: c.text),
        ),
        Text(
          group.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.bodySmall.copyWith(color: c.textSecondary),
        ),
        Text(
          countLabel(group.items.length, 'song'),
          maxLines: 1,
          style: t.caption.copyWith(color: c.textTertiary),
        ),
      ],
      trailing: Icon(Icons.play_circle_outline_rounded, color: c.text),
    );
  }
}

/// A playlist the assistant drafted. Nothing is saved until Save is tapped.
class DraftCardTile extends StatelessWidget {
  const DraftCardTile({
    super.key,
    required this.draft,
    required this.onSave,
    required this.onDiscard,
    required this.onPlay,
  });

  final DraftCard draft;
  final VoidCallback onSave;
  final VoidCallback onDiscard;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final id = draft.draftId;
    final accent = context.accent.color;
    final description = draft.description;
    final preview = draft.tracks.take(3).toList();

    final Widget footer = switch (draft.status) {
      DraftStatus.pending || DraftStatus.failed => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (draft.status == DraftStatus.failed)
            Padding(
              padding: EdgeInsets.only(bottom: sp.xs),
              child: Text(
                draft.error ?? "Couldn't save the playlist",
                style: t.bodySmall.copyWith(color: c.danger),
              ),
            ),
          Wrap(
            spacing: sp.xs,
            runSpacing: sp.xxs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton(
                key: Key('draft-save-$id'),
                onPressed: onSave,
                child: Text(
                  draft.status == DraftStatus.failed
                      ? 'Try again'
                      : 'Save playlist',
                ),
              ),
              TextButton(
                key: Key('draft-discard-$id'),
                onPressed: onDiscard,
                child: const Text('Discard'),
              ),
            ],
          ),
        ],
      ),
      DraftStatus.saving => Row(
        children: [
          SizedBox.square(
            dimension: TempoTokens.size.iconSmall,
            child: CircularProgressIndicator(
              strokeWidth: TempoTokens.size.spinnerStroke,
            ),
          ),
          SizedBox(width: sp.xs),
          Flexible(
            child: Text(
              'Saving ${draft.added} of ${draft.count}',
              style: t.bodySmall.copyWith(color: c.textSecondary),
            ),
          ),
        ],
      ),
      DraftStatus.saved => Row(
        children: [
          Icon(Icons.check_circle_rounded, color: accent, size: 20),
          SizedBox(width: sp.xs),
          Flexible(
            child: Text(
              'Saved to Playlists',
              style: t.bodySmall.copyWith(color: c.textSecondary),
            ),
          ),
        ],
      ),
      DraftStatus.discarded => Text(
        'Not saved',
        style: t.bodySmall.copyWith(color: c.textTertiary),
      ),
    };

    final canPlay =
        draft.status == DraftStatus.pending ||
        draft.status == DraftStatus.failed ||
        draft.status == DraftStatus.saved;

    return Padding(
      padding: EdgeInsets.only(top: sp.xs),
      child: DecoratedBox(
        key: Key('draft-card-$id'),
        decoration: BoxDecoration(
          color: c.surface2,
          borderRadius: TempoTokens.radius.cardAll,
          border: Border.all(color: accent.withValues(alpha: 0.4)),
        ),
        child: Padding(
          padding: EdgeInsets.all(sp.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'PLAYLIST DRAFT',
                      style: t.label.copyWith(color: c.textSecondary),
                    ),
                  ),
                  if (canPlay)
                    IconButton(
                      key: Key('draft-play-$id'),
                      tooltip: 'Play these songs',
                      onPressed: onPlay,
                      icon: const Icon(Icons.play_arrow_rounded),
                    ),
                ],
              ),
              Semantics(
                header: true,
                child: Text(
                  draft.name,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: t.titleMedium.copyWith(color: c.text),
                ),
              ),
              Text(
                countLabel(draft.count, 'song'),
                style: t.bodySmall.copyWith(color: c.textSecondary),
              ),
              if (description != null && description.trim().isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(top: sp.xxs),
                  child: Text(
                    description,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodySmall.copyWith(color: c.textSecondary),
                  ),
                ),
              if (preview.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(top: sp.xs),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final track in preview)
                        Text(
                          '${track.title} · ${track.artist}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.bodySmall.copyWith(color: c.textTertiary),
                        ),
                      if (draft.count > preview.length)
                        Text(
                          'and ${draft.count - preview.length} more',
                          style: t.bodySmall.copyWith(color: c.textTertiary),
                        ),
                    ],
                  ),
                ),
              SizedBox(height: sp.sm),
              footer,
            ],
          ),
        ),
      ),
    );
  }
}

/// What the assistant did to the player, one chip each. The latest can be
/// undone.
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
              child: Padding(
                padding: EdgeInsets.only(
                  left: sp.sm,
                  right: (note.actionId == undoableId && !note.undone)
                      ? sp.xxs
                      : sp.sm,
                  top: sp.xxs,
                  bottom: sp.xxs,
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
                        child: const Text('Undo'),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The Now playing card: the song that started, with what was done to the
/// queue and Undo inside it. [block] holds what started; [notes] are the
/// reply's action notes, whose latest undoable one shows Undo.
class NowPlayingCard extends StatelessWidget {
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
  Widget build(BuildContext context) {
    // A stand-in: the card itself is built by the cards task.
    return CardsBlockView(block: block, onPlay: onPlay);
  }
}
