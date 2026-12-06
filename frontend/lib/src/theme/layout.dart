import 'package:flutter/widgets.dart';

/// Whether the phone is on its side. Every screen that lays out differently
/// in landscape asks here, so they all switch at the same moment and portrait
/// keeps the layouts it was drawn with.
extension TempoLayout on BuildContext {
  /// True when the screen is wider than it is tall.
  bool get landscape => MediaQuery.orientationOf(this) == Orientation.landscape;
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
