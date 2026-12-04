import 'package:flutter/material.dart';
import 'package:frontend/src/theme/theme.dart';

/// A small capitals label over a rounded card of rows (Settings, Appearance).
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    required this.label,
    required this.cardKey,
    required this.children,
  });

  final String label;

  /// Key of the card itself, so a test (or a screenshot) can find it.
  final Key cardKey;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const sp = TempoTokens.space;
    final gutter = TempoTokens.size.gutter;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, sp.md, gutter, sp.xs),
          child: Semantics(
            header: true,
            child: Text(
              label.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TempoTokens.type.label.copyWith(color: c.textSecondary),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: DecoratedBox(
            key: cardKey,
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
                    for (var i = 0; i < children.length; i++) ...[
                      if (i > 0)
                        Divider(
                          height: TempoTokens.size.hairlineWidth,
                          thickness: TempoTokens.size.hairlineWidth,
                          color: c.hairline,
                        ),
                      children[i],
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// One row of a [SettingsGroup]: an optional icon, a title and a line under
/// it, and something at the end. At least 60 dp tall (64 when [tall]); it
/// grows with the text instead of clipping.
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.leading,
    this.trailing,
    this.onTap,
    this.tall = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;

  /// Replaces [icon], for a spinner or a radio.
  final Widget? leading;

  /// Defaults to a chevron when the row can be tapped.
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool tall;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final sub = subtitle;
    final lead =
        leading ??
        (icon == null
            ? null
            : Icon(icon, color: c.text, size: TempoTokens.size.icon));
    final end =
        trailing ??
        (onTap == null
            ? null
            : Icon(Icons.chevron_right_rounded, color: c.textTertiary));

    return MergeSemantics(
      child: Semantics(
        button: onTap != null,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: tall
                  ? TempoTokens.size.listRowTall
                  : TempoTokens.size.listRow,
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: sp.md, vertical: sp.xs),
              child: Row(
                children: [
                  if (lead != null) ...[lead, SizedBox(width: sp.md)],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: t.titleSmall.copyWith(color: c.text),
                        ),
                        if (sub != null)
                          Text(
                            sub,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: t.bodySmall.copyWith(color: c.textSecondary),
                          ),
                      ],
                    ),
                  ),
                  if (end != null) ...[SizedBox(width: sp.sm), end],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
