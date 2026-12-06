import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/buttons.dart';

/// Under "No results" on Search: offers to hand the words to the assistant,
/// which can look by mood, artist or film where a title search cannot.
/// Only the button asks; the rest of the card is not a tap target.
class AskTempoCard extends StatelessWidget {
  const AskTempoCard({super.key, required this.query, required this.onAsk});

  /// What was searched for, shown in quotes under the title.
  final String query;

  /// The Ask Tempo button was pressed.
  final VoidCallback onAsk;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accent = context.accent.color;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;

    return DecoratedBox(
      key: const Key('ask-card'),
      decoration: BoxDecoration(
        color: c.surface1,
        borderRadius: TempoTokens.radius.cardAll,
      ),
      child: Padding(
        padding: EdgeInsets.all(sp.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                DecoratedBox(
                  key: const Key('ask-card-badge'),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: TempoTokens.wash.tintTile),
                    borderRadius: TempoTokens.radius.thumbAll,
                  ),
                  child: SizedBox.square(
                    dimension: TempoTokens.size.avatar,
                    child: Icon(
                      Icons.auto_awesome_rounded,
                      color: accent,
                      size: TempoTokens.size.icon,
                    ),
                  ),
                ),
                SizedBox(width: sp.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Ask Tempo to find it',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.cardTitle.copyWith(color: c.text),
                      ),
                      Text(
                        '"${query.trim()}"',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.bodySmall.copyWith(color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            SizedBox(height: sp.sm),
            Text(
              'The assistant can look by mood, artist or film.',
              style: t.body.copyWith(color: c.textSecondary),
            ),
            SizedBox(height: sp.md),
            PillButton(
              key: const Key('ask-card-button'),
              label: 'Ask Tempo',
              icon: Icons.auto_awesome_rounded,
              wide: true,
              onPressed: onAsk,
            ),
          ],
        ),
      ),
    );
  }
}
