import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:tempo/src/theme/tokens.dart';

/// Whether the phone is on its side. Every screen that lays out differently
/// in landscape asks here, so they all switch at the same moment and portrait
/// keeps the layouts it was drawn with.
extension TempoLayout on BuildContext {
  /// True when the screen is wider than it is tall.
  bool get landscape => MediaQuery.orientationOf(this) == Orientation.landscape;

  /// The padding of a form page (connect, sign in). Portrait keeps
  /// [portrait]. On its side the form keeps [TempoSizes.formMaxWidth],
  /// centred, and starts nearer the top, as the screen is short.
  EdgeInsets formPadding(EdgeInsets portrait) {
    if (!landscape) return portrait;
    final mq = MediaQuery.of(this);
    final width = mq.size.width - mq.padding.horizontal;
    final side = math.max(
      portrait.left,
      (width - TempoTokens.size.formMaxWidth) / 2,
    );
    final top = TempoTokens.space.lg;
    return EdgeInsets.fromLTRB(side, top, side, portrait.bottom);
  }
}

/// Centres [child] and caps its width at [maxWidth], so a form or a list on a
/// wide screen keeps the measure it was drawn for instead of stretching.
class ContentWidth extends StatelessWidget {
  const ContentWidth({super.key, required this.maxWidth, required this.child});

  final double maxWidth;
  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );
}
