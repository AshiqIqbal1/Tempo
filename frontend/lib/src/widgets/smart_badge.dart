import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';

/// The mark of a smart playlist: a small dark pill with a sparkle and "Smart",
/// readable over any cover accent and over the page background alike.
class SmartBadge extends StatelessWidget {
  const SmartBadge({super.key = const Key('smart-badge')});

  /// The sparkle is a little smaller than a row icon, to sit with the label.
  static const _iconSize = 14.0;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;

    return Semantics(
      label: 'Smart playlist',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.scrim,
          borderRadius: TempoTokens.radius.pillAll,
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: sp.xs, vertical: sp.xxs),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.auto_awesome_rounded, size: _iconSize, color: c.white),
              SizedBox(width: sp.xxs),
              Text('Smart', style: t.label.copyWith(color: c.white)),
            ],
          ),
        ),
      ),
    );
  }
}
