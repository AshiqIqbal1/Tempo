import 'package:flutter/material.dart';
import 'package:frontend/src/theme/theme.dart';

class TempoNavItem {
  const TempoNavItem({
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

/// The floating pill navigation bar: the selected destination expands into
/// an accent pill with its label, the others are bare icons.
class TempoNavBar extends StatelessWidget {
  const TempoNavBar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelected,
  });

  final List<TempoNavItem> items;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  /// Labels stop growing here, as the Material navigation bar's do: the pill
  /// has to fit a 360 dp phone at any font scale.
  static const double _maxLabelScale = 1.3;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final accent = context.accent;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: _maxLabelScale,
      child: Container(
        height: z.navHeight,
        margin: EdgeInsets.symmetric(horizontal: sp.md),
        padding: EdgeInsets.symmetric(horizontal: sp.xs),
        decoration: BoxDecoration(
          color: c.navSurface,
          borderRadius: TempoTokens.radius.pillAll,
          boxShadow: TempoTokens.shadow.floating,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            for (var i = 0; i < items.length; i++)
              if (i == selectedIndex)
                Flexible(
                  child: _SelectedItem(item: items[i], accent: accent),
                )
              else
                _Item(item: items[i], onTap: () => onSelected(i)),
          ],
        ),
      ),
    );
  }
}

class _Item extends StatelessWidget {
  const _Item({required this.item, required this.onTap});

  final TempoNavItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final z = TempoTokens.size;
    return Semantics(
      button: true,
      selected: false,
      label: item.label,
      excludeSemantics: true,
      onTap: onTap,
      child: GestureDetector(
        key: const Key('nav-item'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: z.minTouch,
          height: z.navHeight,
          child: Icon(
            item.icon,
            color: context.colors.textSecondary,
            size: z.icon,
          ),
        ),
      ),
    );
  }
}

class _SelectedItem extends StatelessWidget {
  const _SelectedItem({required this.item, required this.accent});

  final TempoNavItem item;
  final TempoAccent accent;

  @override
  Widget build(BuildContext context) {
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    return Semantics(
      button: true,
      selected: true,
      label: item.label,
      excludeSemantics: true,
      child: Center(
        child: DecoratedBox(
          key: const Key('nav-selected-pill'),
          decoration: BoxDecoration(
            color: accent.color,
            borderRadius: TempoTokens.radius.pillAll,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: z.navItem,
              minWidth: z.navItem,
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: sp.md),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(item.selectedIcon, color: accent.onColor, size: z.icon),
                  SizedBox(width: sp.xxs),
                  Flexible(
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TempoTokens.type.button.copyWith(
                        color: accent.onColor,
                      ),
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
