import 'package:flutter/material.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_card_parts.dart';
import 'package:tempo/src/views/assistant/chat_cards.dart';
import 'package:tempo/src/widgets/format.dart';

// The board's own sizes for the asking-back cards.
const double _choiceRadius = 18;
const double _choiceCover = 48;
const double _missingRadius = 20;
const double _missingDisc = 40;
const double _closestCover = 44;
const double _listRadius = 18;

/// "Which one do you mean?": each candidate as a card with its cover, why it
/// may be the one and a Play button, then a quiet None of these. The question
/// itself is the reply's own text, so it is not drawn again here.
class ChoicesBlockView extends StatelessWidget {
  const ChoicesBlockView({
    super.key,
    required this.block,
    required this.onPlay,
    required this.onNone,
  });

  final ChoicesBlock block;
  final PlayCards onPlay;
  final VoidCallback onNone;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    if (block.items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: sp.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final choice in block.items)
            Padding(
              padding: EdgeInsets.only(bottom: sp.xs),
              child: _ChoiceCard(
                key: Key('choice-${choice.card.id}'),
                choice: choice,
                onTap: () => onPlay(choice.playable, 0),
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: CardChip(
              key: const Key('choices-none'),
              label: 'None of these',
              onTap: onNone,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChoiceCard extends StatelessWidget {
  const _ChoiceCard({super.key, required this.choice, required this.onTap});

  final AssistantChoice choice;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final accent = context.accent;
    final card = choice.card;
    final album = choice.album;
    final title = album && _hasAlbumName(card) ? card.album : card.title;
    final reason = choice.reason.isNotEmpty
        ? choice.reason
        : album
        ? _albumLine(choice)
        : '';
    return Semantics(
      button: true,
      label: album
          ? 'Play the album $title by ${card.artist}'
          : 'Play ${card.title} by ${card.artist}',
      hint: reason.isEmpty ? null : reason,
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: c.surface1,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(_choiceRadius),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.all(sp.xs),
            child: Row(
              children: [
                CardCover(trackId: card.id, size: _choiceCover),
                SizedBox(width: sp.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.titleSmall.copyWith(color: c.text),
                      ),
                      if (reason.isNotEmpty)
                        Row(
                          children: [
                            Icon(
                              _reasonIcon(reason),
                              size: 14,
                              color: accent.color,
                            ),
                            SizedBox(width: sp.xxs),
                            Flexible(
                              child: Text(
                                reason,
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
                SizedBox(width: sp.xs),
                RoundPlayButton(
                  key: Key('choice-play-${card.id}'),
                  background: accent.color,
                  iconColor: accent.onColor,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// An album choice carries its name in the card; a missing one falls back
  /// to the card's title.
  static bool _hasAlbumName(AssistantCard card) =>
      card.album.trim().isNotEmpty && card.album != 'Unknown Album';

  static String _albumLine(AssistantChoice choice) => choice.tracks.isEmpty
      ? 'Album'
      : 'Album · ${countLabel(choice.tracks.length, 'song')}';
}

/// The small icon in front of a reason, picked from its words.
IconData _reasonIcon(String reason) {
  final r = reason.toLowerCase();
  if (r.contains('ask') || r.contains('mention')) {
    return Icons.chat_bubble_outline_rounded;
  }
  if (r.contains('queue')) return Icons.queue_music_outlined;
  if (r.contains('play') || r.contains('last') || r.contains('earlier')) {
    return Icons.history_rounded;
  }
  return Icons.music_note_rounded;
}

/// "Not in your library": what was looked for, the nearest matches the
/// library does have, then Search all songs and Songs like it.
class MissingBlockView extends StatelessWidget {
  const MissingBlockView({
    super.key,
    required this.block,
    required this.onPlay,
    required this.onSearchAll,
    required this.onSongsLike,
  });

  final MissingBlock block;
  final PlayCards onPlay;
  final void Function(String query) onSearchAll;
  final void Function(String query) onSongsLike;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final closest = block.closest;
    return Padding(
      padding: EdgeInsets.only(top: sp.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            key: const Key('missing-card'),
            color: c.surface1,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(_missingRadius),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: c.surface2,
                      shape: BoxShape.circle,
                    ),
                    child: SizedBox.square(
                      dimension: _missingDisc,
                      child: Icon(
                        Icons.search_off_rounded,
                        size: 22,
                        color: c.text,
                      ),
                    ),
                  ),
                  SizedBox(width: sp.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            'Not in your library',
                            style: t.titleSmall.copyWith(color: c.text),
                          ),
                        ),
                        Text(
                          "${block.query.trim().isEmpty ? 'That' : block.query} "
                          "isn't in your music. I only play what you own.",
                          style: t.bodySmall.copyWith(color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (closest.isNotEmpty) ...[
            Padding(
              padding: EdgeInsets.only(top: sp.sm, bottom: sp.xxs / 2),
              child: const CardGroupLabel(
                'Closest matches',
                key: Key('missing-closest-label'),
              ),
            ),
            Material(
              color: c.surface2,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(_listRadius),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (var i = 0; i < closest.length; i++)
                    TrackCardTile(
                      key: Key('missing-track-${closest[i].id}'),
                      card: closest[i],
                      coverSize: _closestCover,
                      onTap: () => onPlay(closest, i),
                    ),
                ],
              ),
            ),
          ],
          Padding(
            padding: EdgeInsets.only(top: sp.xs),
            child: Wrap(
              spacing: sp.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                CardChip(
                  key: const Key('missing-search-all'),
                  icon: Icons.search_rounded,
                  label: 'Search all songs',
                  onTap: () => onSearchAll(block.query),
                ),
                CardChip(
                  key: const Key('missing-songs-like'),
                  icon: Icons.auto_awesome_rounded,
                  label: 'Songs like it',
                  onTap: () => onSongsLike(block.query),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
