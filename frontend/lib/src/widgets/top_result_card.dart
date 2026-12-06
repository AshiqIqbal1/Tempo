import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/track_row.dart';

/// The best match for a search, drawn as a card above the other results: a
/// 92 dp cover, the title, the artist and album line, and a round play
/// button.
///
/// The whole card is one tap target, like a song row, and the play button
/// does the same thing as a tap anywhere else on it. The caller decides what
/// that is (the Search page loads the result list into the queue starting at
/// this song). The button always shows a play icon; [playing] marks the song
/// that is playing now with an accent title and the little bars.
///
/// A screen reader hears one button, "title, subtitle". The play button
/// inside is not announced on its own.
class TopResultCard extends StatelessWidget {
  const TopResultCard({
    super.key,
    required this.title,
    required this.subtitle,
    this.coverUrl,
    this.coverAccent,
    this.playing = false,
    this.onTap,
  });

  final String title;

  /// The artist and album line.
  final String subtitle;

  /// The song's cover. Without one the cover shows its accent tile.
  final String? coverUrl;

  /// The track's `accent`, shown on the cover until its image loads.
  final String? coverAccent;

  /// The song that is playing now: accent title and the bars.
  final bool playing;

  /// Called by a tap on the card and by the play button.
  final VoidCallback? onTap;

  // Measurements from the board that no other widget shares.
  static const _padding = 14.0;
  static const _coverSize = 92.0;
  static const _titleGap = 2.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final accent = context.accent.color;
    final hasSubtitle = subtitle.isNotEmpty;

    // The bars line up with the first row of the artist line, which is as
    // tall as the text scale makes it.
    final firstRow = MediaQuery.textScalerOf(
      context,
    ).scale(t.bodySmall.fontSize! * t.bodySmall.height!);

    final artistLine = !hasSubtitle && !playing
        ? null
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (playing) ...[
                SizedBox(
                  height: firstRow,
                  child: const Center(widthFactor: 1, child: NowPlayingBars()),
                ),
                if (hasSubtitle) SizedBox(width: sp.xs),
              ],
              if (hasSubtitle)
                Expanded(
                  child: Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodySmall.copyWith(color: c.textSecondary),
                  ),
                ),
            ],
          );

    return Semantics(
      button: onTap != null,
      selected: playing,
      label: hasSubtitle ? '$title, $subtitle' : title,
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        key: const Key('top-result'),
        color: c.surface1,
        shape: RoundedRectangleBorder(borderRadius: TempoTokens.radius.cardAll),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          excludeFromSemantics: true,
          child: Padding(
            padding: const EdgeInsets.all(_padding),
            child: Row(
              children: [
                TempoCover(
                  url: coverUrl,
                  accent: coverAccent,
                  size: _coverSize,
                  radius: TempoTokens.radius.thumbAll,
                ),
                SizedBox(width: sp.md),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.titleMedium.copyWith(
                          color: playing ? accent : c.text,
                        ),
                      ),
                      if (artistLine != null) ...[
                        const SizedBox(height: _titleGap),
                        artistLine,
                      ],
                    ],
                  ),
                ),
                SizedBox(width: sp.sm),
                PlayFab(
                  key: const Key('top-result-play'),
                  size: TempoTokens.size.minTouch,
                  onPressed: onTap,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
