import 'package:flutter/material.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/cover.dart';

/// One track in a list: a cover (or a number), title and artist, and an
/// optional trailing widget. At least 68 dp tall; it grows rather than
/// clips when the font scale is large.
class TrackRow extends StatelessWidget {
  const TrackRow({
    super.key,
    required this.title,
    this.subtitle,
    this.coverUrl,
    this.coverAccent,
    this.number,
    this.playing = false,
    this.trailing,
    this.onTap,
    this.onLongPress,
  });

  final String title;
  final String? subtitle;

  /// Cover to show on the left. Ignored when [number] is given.
  final String? coverUrl;

  /// The track's `accent`, shown on the cover until its image loads.
  final String? coverAccent;

  /// Show a track number instead of a cover (album and playlist pages).
  final int? number;

  /// The track that is playing now: accent title and animated-looking bars.
  final bool playing;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    final accent = context.accent.color;
    final sub = subtitle;
    final numbered = number != null;

    final Widget lead = numbered
        ? SizedBox(
            width: z.numberColumn,
            child: Center(
              child: playing
                  ? const NowPlayingBars()
                  : Text(
                      '$number',
                      maxLines: 1,
                      style: t.numeral.copyWith(color: c.textTertiary),
                    ),
            ),
          )
        : TempoCover(url: coverUrl, accent: coverAccent, size: z.rowCover);

    final subtitleLine = sub == null && !(playing && !numbered)
        ? null
        : Row(
            children: [
              if (playing && !numbered) ...[
                const NowPlayingBars(),
                SizedBox(width: TempoTokens.space.xs),
              ],
              if (sub != null)
                Expanded(
                  child: Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodySmall.copyWith(color: c.textSecondary),
                  ),
                ),
            ],
          );

    return Semantics(
      button: onTap != null,
      selected: playing,
      label: sub == null ? title : '$title, $sub',
      excludeSemantics: true,
      onTap: onTap,
      onLongPress: onLongPress,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        excludeFromSemantics: true,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: z.rowHeight),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: z.gutter),
            child: Row(
              children: [
                lead,
                SizedBox(width: TempoTokens.space.sm),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.titleSmall.copyWith(
                          color: playing ? accent : c.text,
                        ),
                      ),
                      ?subtitleLine,
                    ],
                  ),
                ),
                if (trailing != null) ...[
                  SizedBox(width: TempoTokens.space.xs),
                  IconTheme.merge(
                    data: IconThemeData(color: c.textSecondary),
                    child: trailing!,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The three small bars that mark the playing track.
class NowPlayingBars extends StatelessWidget {
  const NowPlayingBars({super.key});

  static const _heights = [0.6, 1.0, 0.4];

  @override
  Widget build(BuildContext context) {
    const z = TempoTokens.size;
    final accent = context.accent.color;
    return ExcludeSemantics(
      child: SizedBox(
        height: z.eqBarsHeight,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var i = 0; i < _heights.length; i++) ...[
              if (i > 0) SizedBox(width: z.eqBarGap),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(z.eqBarGap / 2),
                ),
                child: SizedBox(
                  width: z.eqBarWidth,
                  height: z.eqBarsHeight * _heights[i],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
