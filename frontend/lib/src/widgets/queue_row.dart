import 'package:flutter/material.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/format.dart';

/// One song under Next up: a small cover, title and artist, the song length
/// and a round remove button. Tap it to jump to the song; swipe it left to
/// take it out of the queue.
class QueueRow extends StatelessWidget {
  const QueueRow({
    super.key,
    required this.track,
    required this.thumbnailUrl,
    required this.onTap,
    this.onRemove,
    this.highlight = false,
  });

  final TrackModel track;
  final String thumbnailUrl;
  final VoidCallback onTap;

  /// Null for a row that repeats a song already in the queue. It has no
  /// remove button and cannot be swiped away, but keeps the button's space so
  /// its text lines up with the other rows.
  final VoidCallback? onRemove;

  /// Marks the song that plays next.
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final remove = onRemove;

    Widget row = InkWell(
      onTap: onTap,
      excludeFromSemantics: true,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: z.listRow),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: z.gutter, vertical: sp.xxs),
          child: Row(
            children: [
              // The button is outside this node: its own semantics would
              // be swallowed by the row's.
              Expanded(
                child: Semantics(
                  button: true,
                  label: '${track.title}, ${track.artist}',
                  excludeSemantics: true,
                  onTap: onTap,
                  child: Row(
                    children: [
                      TempoCover(
                        url: thumbnailUrl,
                        accent: track.accent,
                        size: z.queueCover,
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
                              style: t.titleSmall.copyWith(color: c.text),
                            ),
                            Text(
                              track.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.bodySmall.copyWith(
                                color: c.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (track.duration > 0) ...[
                        SizedBox(width: sp.sm),
                        Text(
                          clockLabel(track.durationValue),
                          key: Key('queue-length-${track.id}'),
                          maxLines: 1,
                          textAlign: TextAlign.end,
                          // The tint behind the next song is too close to the
                          // tertiary grey, so there it is one step lighter.
                          style: t.bodySmall.copyWith(
                            color: highlight ? c.textSecondary : c.textTertiary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              SizedBox(width: sp.sm),
              if (remove != null)
                _RemoveButton(track: track, onPressed: remove)
              else
                SizedBox.square(dimension: z.navItem),
            ],
          ),
        ),
      ),
    );
    if (highlight) {
      row = Padding(
        padding: EdgeInsets.symmetric(horizontal: sp.sm, vertical: sp.xxs),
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
    if (remove == null) return row;
    return Dismissible(
      key: ValueKey('queue_${track.id}'),
      direction: DismissDirection.endToStart,
      background: ColoredBox(
        key: const Key('queue-remove-bg'),
        color: c.danger,
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Padding(
            padding: EdgeInsetsDirectional.only(end: z.gutter),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.delete_rounded, color: c.onAccentDark),
                SizedBox(width: sp.xs),
                Text('Remove', style: t.chip.copyWith(color: c.onAccentDark)),
              ],
            ),
          ),
        ),
      ),
      onDismissed: (_) => remove(),
      child: row,
    );
  }
}

/// The round cross at the end of a row. The whole square answers a tap, not
/// only the circle, so a tap that just misses the circle does not jump to
/// the song instead.
class _RemoveButton extends StatelessWidget {
  const _RemoveButton({required this.track, required this.onPressed});

  final TrackModel track;
  final VoidCallback onPressed;

  /// The cross is a little smaller than the icon size in the theme.
  static const _crossSize = 22.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      label: 'Remove ${track.title} from the queue',
      excludeSemantics: true,
      onTap: onPressed,
      child: SizedBox.square(
        key: Key('queue-remove-${track.id}'),
        dimension: TempoTokens.size.navItem,
        // The fill sits under the ink so the ripple shows on top of it.
        child: Stack(
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: c.hairline,
                  shape: BoxShape.circle,
                ),
              ),
            ),
            Positioned.fill(
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: onPressed,
                  customBorder: const CircleBorder(),
                  excludeFromSemantics: true,
                  child: Center(
                    child: Icon(
                      Icons.close_rounded,
                      size: _crossSize,
                      color: c.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
