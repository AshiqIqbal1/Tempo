import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';

/// The smallest size a tappable has in the chat cards.
const double cardTapSize = 44;

/// A cover from the song's id, the way every card in the chat shows one.
class CardCover extends ConsumerWidget {
  const CardCover({
    super.key,
    required this.trackId,
    required this.size,
    this.radius = 12,
  });

  final int trackId;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final urls = ref.watch(mediaUrlsProvider);
    return TempoCover(
      url: urls.thumbnail(trackId).toString(),
      size: size,
      radius: BorderRadius.circular(radius),
    );
  }
}

/// A round play button. Without [onTap] it is only a drawing: the row or card
/// around it is the button, so a screen reader hears one control, not two.
class RoundPlayButton extends StatelessWidget {
  const RoundPlayButton({
    super.key,
    required this.background,
    required this.iconColor,
    this.size = cardTapSize,
    this.icon = Icons.play_arrow_rounded,
    this.onTap,
    this.semanticLabel,
    this.lifted = false,
  });

  final Color background;
  final Color iconColor;
  final double size;
  final IconData icon;
  final VoidCallback? onTap;
  final String? semanticLabel;

  /// A soft shadow, for a button that sits over a cover.
  final bool lifted;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final glyph = Icon(icon, size: size * 0.6, color: iconColor);
    final disc = SizedBox.square(
      dimension: size,
      child: Center(child: glyph),
    );
    final tap = onTap;
    if (tap == null) {
      return ExcludeSemantics(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: background,
            shape: BoxShape.circle,
            boxShadow: lifted ? _lift(c) : null,
          ),
          child: disc,
        ),
      );
    }
    return Semantics(
      button: true,
      label: semanticLabel,
      excludeSemantics: true,
      onTap: tap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: lifted ? _lift(c) : null,
        ),
        child: Material(
          color: background,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(onTap: tap, child: disc),
        ),
      ),
    );
  }

  static List<BoxShadow> _lift(TempoColors c) => [
    BoxShadow(
      color: c.scrim.withValues(alpha: 0.45),
      blurRadius: 12,
      offset: const Offset(0, 4),
    ),
  ];
}

/// How a [CardPill] is filled.
enum PillKind {
  /// The accent, for the one thing to do.
  solid,

  /// A quiet fill, for the other actions.
  tonal,

  /// An outline and no fill.
  ghost,

  /// Words only, for the way out.
  quiet,
}

/// A pill-shaped button at least 44 px high, as the board draws them.
class CardPill extends StatelessWidget {
  const CardPill({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.kind = PillKind.tonal,
    this.expand = false,
    this.height = cardTapSize,
    this.background,
  });

  final String label;
  final VoidCallback onTap;
  final IconData? icon;
  final PillKind kind;

  /// Fill the width, with the words in the middle.
  final bool expand;
  final double height;

  /// A fill of your own, for a pill that sits on a tinted card.
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    final accent = context.accent;
    final solid = kind == PillKind.solid;
    final fill =
        background ??
        switch (kind) {
          PillKind.solid => accent.color,
          PillKind.tonal => c.surface2,
          PillKind.ghost || PillKind.quiet => Colors.transparent,
        };
    final ink = switch (kind) {
      PillKind.solid => accent.onColor,
      PillKind.tonal || PillKind.ghost => c.text,
      PillKind.quiet => c.textSecondary,
    };
    final style = solid
        ? t.button
        : t.button.copyWith(fontSize: 14, height: 18 / 14);
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: fill,
        shape: StadiumBorder(
          side: kind == PillKind.ghost
              ? BorderSide(color: c.outline)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: height,
              minWidth: cardTapSize,
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: solid ? 20 : 16),
              child: Row(
                mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: solid ? 22 : 18, color: ink),
                    SizedBox(width: solid ? 8 : 6),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style.copyWith(color: ink),
                    ),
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

/// A small quiet chip: 36 px of pill inside a 44 px target.
class CardChip extends StatelessWidget {
  const CardChip({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
  });

  final String label;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      // The pill is 36 px high; the strip around it takes the tap too, so
      // the target is the full 44 px.
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: cardTapSize,
            minWidth: cardTapSize,
          ),
          child: Center(
            widthFactor: 1,
            child: Material(
              color: c.surface2,
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onTap,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: TempoTokens.size.chipHeight,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (icon != null) ...[
                          Icon(icon, size: 18, color: c.text),
                          const SizedBox(width: 6),
                        ],
                        Text(label, style: t.chip.copyWith(color: c.text)),
                      ],
                    ),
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

/// The small uppercase label that heads a group ("Closest matches").
class CardGroupLabel extends StatelessWidget {
  const CardGroupLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      header: true,
      child: Text(
        text.toUpperCase(),
        style: TempoTokens.type.label.copyWith(color: c.textSecondary),
      ),
    );
  }
}
