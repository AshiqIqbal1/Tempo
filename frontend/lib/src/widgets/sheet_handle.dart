import 'package:flutter/material.dart';
import 'package:frontend/src/theme/theme.dart';

/// The small bar at the top of a bottom sheet.
class SheetHandle extends StatelessWidget {
  const SheetHandle({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: TempoTokens.space.xs),
      child: Center(
        child: SizedBox(
          key: const Key('sheet-handle'),
          width: TempoTokens.size.sheetHandleWidth,
          height: TempoTokens.size.sheetHandleHeight,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: context.colors.outline,
              borderRadius: TempoTokens.radius.pillAll,
            ),
          ),
        ),
      ),
    );
  }
}
