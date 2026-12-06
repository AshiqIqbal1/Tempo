import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';

/// A section title with an optional action on the right ("See all").
class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.actionLabel,
    this.onAction,
    this.actionKey,
  });

  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  /// Key of the action button, for a test or a caller that needs to find it.
  final Key? actionKey;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    final label = actionLabel;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        TempoTokens.size.gutter,
        sp.lg,
        TempoTokens.size.gutter,
        sp.xs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TempoTokens.type.titleMedium.copyWith(
                  color: context.colors.text,
                ),
              ),
            ),
          ),
          if (label != null)
            TextButton(
              key: actionKey,
              onPressed: onAction,
              child: Text(
                label,
                style: TempoTokens.type.bodySmall.copyWith(
                  color: context.accent.color,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
