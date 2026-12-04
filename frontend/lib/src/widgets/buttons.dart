import 'package:flutter/material.dart';
import 'package:frontend/src/theme/theme.dart';

/// A pill button: accent-filled when [primary], outlined otherwise.
class PillButton extends StatelessWidget {
  const PillButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.primary = true,
    this.wide = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool primary;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: TempoTokens.size.icon),
          SizedBox(width: TempoTokens.space.xs),
        ],
        Flexible(
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ],
    );
    final button = primary
        ? FilledButton(onPressed: onPressed, child: content)
        : OutlinedButton(onPressed: onPressed, child: content);
    return wide ? SizedBox(width: double.infinity, child: button) : button;
  }
}

/// The round accent play button.
class PlayFab extends StatelessWidget {
  const PlayFab({
    super.key,
    required this.onPressed,
    this.icon = Icons.play_arrow_rounded,
    this.semanticLabel = 'Play',
    this.light = false,
  });

  final VoidCallback? onPressed;
  final IconData icon;
  final String semanticLabel;

  /// White with a dark icon, for sitting on a cover (the hero card), instead
  /// of the accent.
  final bool light;

  @override
  Widget build(BuildContext context) {
    final accent = context.accent;
    final size = TempoTokens.size.fab;
    final fill = light ? context.colors.white : accent.color;
    final ink = light ? context.colors.onAccentDark : accent.onColor;
    return Semantics(
      button: true,
      label: semanticLabel,
      excludeSemantics: true,
      onTap: onPressed,
      child: Material(
        color: fill,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: SizedBox.square(
            dimension: size,
            child: Icon(icon, color: ink, size: TempoTokens.size.iconMedium),
          ),
        ),
      ),
    );
  }
}

/// A rounded filter chip: the selected one is light on dark.
class TempoChip extends StatelessWidget {
  const TempoChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: selected ? c.text : c.surface2,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: TempoTokens.size.chipHeight),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: TempoTokens.space.md),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TempoTokens.type.chip.copyWith(
                    color: selected ? c.bg : c.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
