import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';

/// A detail page on a phone turned on its side: what the page is about (the
/// cover, the name, Play) in a pane on the left, and the songs scrolling
/// beside it, so the songs show at once instead of below a header taller than
/// the screen.
///
/// [pane] is told the size it has, so it can fit its cover to the height. It
/// scrolls on its own when a large font makes it taller than the screen. The
/// pane comes first for a screen reader, as the header does in portrait.
class SidePaneLayout extends StatelessWidget {
  const SidePaneLayout({
    super.key,
    required this.pane,
    required this.slivers,
    this.controller,
  });

  final Widget Function(BuildContext context, Size size) pane;
  final List<Widget> slivers;

  /// The songs' scroll position.
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    const z = TempoTokens.size;
    return LayoutBuilder(
      builder: (context, box) {
        final width = math.min(
          box.maxWidth * z.sidePaneFraction,
          z.sidePaneMaxWidth,
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              key: const Key('side-pane'),
              width: width,
              child: SingleChildScrollView(
                child: pane(context, Size(width, box.maxHeight)),
              ),
            ),
            Expanded(
              child: CustomScrollView(controller: controller, slivers: slivers),
            ),
          ],
        );
      },
    );
  }
}
