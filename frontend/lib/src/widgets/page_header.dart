import 'package:flutter/material.dart';
import 'package:frontend/src/theme/theme.dart';

/// The top of a screen: a 56 dp row with a back button (and actions at the
/// end), then the title in Space Grotesk and an optional subtitle.
class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.actions = const [],
    this.showBack = true,
    this.onBack,
  });

  final String title;
  final String? subtitle;

  /// Icon buttons at the end of the top row.
  final List<Widget> actions;
  final bool showBack;

  /// Defaults to popping the current route.
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    const t = TempoTokens.type;
    final c = context.colors;
    final sub = subtitle;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: TempoTokens.size.appBarHeight,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: sp.xs),
            child: Row(
              children: [
                if (showBack)
                  IconButton(
                    tooltip: 'Back',
                    onPressed: onBack ?? () => Navigator.maybePop(context),
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                const Spacer(),
                ...actions,
              ],
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: TempoTokens.size.gutter),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.titleLarge.copyWith(color: c.text),
                ),
              ),
              if (sub != null)
                Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodySmall.copyWith(color: c.textSecondary),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
