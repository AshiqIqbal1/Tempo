import 'package:flutter/material.dart';
import 'package:frontend/src/theme/theme.dart';

/// A full-screen message with an icon tile: empty library, server
/// unreachable, nothing found. Scrolls instead of overflowing on a short or
/// zoomed screen.
class TempoStateView extends StatelessWidget {
  const TempoStateView({
    super.key,
    required this.icon,
    required this.title,
    this.body,
    this.tint,
    this.actions = const [],
    this.footer,
  });

  final IconData icon;
  final String title;
  final String? body;

  /// Colour of the icon and its tile. Defaults to the screen accent.
  final Color? tint;
  final List<Widget> actions;
  final String? footer;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final color = tint ?? context.accent.color;
    final body = this.body;
    final footer = this.footer;

    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          // Always scrollable, so pull to refresh works on an empty screen.
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.hasBoundedHeight
                  ? constraints.maxHeight
                  : 0,
            ),
            child: Center(
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: sp.xl,
                  vertical: sp.lg,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DecoratedBox(
                      key: const Key('state-icon-tile'),
                      decoration: BoxDecoration(
                        color: color.withValues(
                          alpha: TempoTokens.wash.tintTile,
                        ),
                        borderRadius: TempoTokens.radius.heroAll,
                      ),
                      child: SizedBox.square(
                        dimension: TempoTokens.size.stateIconTile,
                        child: Icon(
                          icon,
                          color: color,
                          size: TempoTokens.size.iconState,
                        ),
                      ),
                    ),
                    SizedBox(height: sp.lg),
                    Semantics(
                      header: true,
                      child: Text(
                        title,
                        textAlign: TextAlign.center,
                        style: t.titleLarge.copyWith(color: c.text),
                      ),
                    ),
                    if (body != null) ...[
                      SizedBox(height: sp.xs),
                      Text(
                        body,
                        textAlign: TextAlign.center,
                        style: t.body.copyWith(color: c.textSecondary),
                      ),
                    ],
                    if (actions.isNotEmpty) ...[
                      SizedBox(height: sp.lg),
                      for (var i = 0; i < actions.length; i++) ...[
                        if (i > 0) SizedBox(height: sp.sm),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            minWidth: TempoTokens.size.stateButtonWidth,
                          ),
                          child: actions[i],
                        ),
                      ],
                    ],
                    if (footer != null) ...[
                      SizedBox(height: sp.md),
                      Text(
                        footer,
                        textAlign: TextAlign.center,
                        style: t.bodySmall.copyWith(color: c.textTertiary),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
