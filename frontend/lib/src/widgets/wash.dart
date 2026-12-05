import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';

/// A gradient wash from the screen's accent, drawn behind [child].
///
/// It is only ever a gradient: no cover image is blurred or stretched to
/// make a background.
class AccentWash extends StatelessWidget {
  /// A wash that fades from the accent at the top of the screen to nothing
  /// over [height] (default: the standard wash height).
  const AccentWash.header({
    super.key,
    required this.child,
    this.height,
    this.strength,
  }) : scroll = null,
       _player = false,
       _deep = false;

  /// The Library's Deeper wash: a tall fade from a strong accent at the top,
  /// through a dimmer accent partway down, to nothing, over the page colour.
  ///
  /// With a [scroll] controller the wash moves up with the page, so it fades
  /// out as you scroll instead of staying behind the top of the screen.
  const AccentWash.deep({super.key, required this.child, this.scroll})
    : height = null,
      strength = null,
      _player = false,
      _deep = true;

  /// The full-screen player background: accent at the top, dimmer accent
  /// near the middle, then the page colour.
  const AccentWash.player({super.key, required this.child})
    : height = null,
      strength = null,
      scroll = null,
      _player = true,
      _deep = false;

  final Widget child;
  final double? height;

  /// The page's scroll position, for the wash that scrolls with it.
  final ScrollController? scroll;

  /// Opacity of the accent at the very top. Defaults to the medium wash.
  final double? strength;
  final bool _player;
  final bool _deep;

  @override
  Widget build(BuildContext context) {
    final accent = context.accent.color;
    const wash = TempoTokens.wash;
    final bg = context.colors.bg;

    if (_player) {
      return Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color.alphaBlend(
                    accent.withValues(alpha: wash.playerTop),
                    bg,
                  ),
                  Color.alphaBlend(
                    accent.withValues(alpha: wash.playerMid),
                    bg,
                  ),
                  bg,
                ],
                stops: [0, wash.playerMidStop, 1],
              ),
            ),
          ),
          child,
        ],
      );
    }

    if (_deep) {
      final fade = IgnorePointer(
        child: DecoratedBox(
          key: const Key('deeper-wash'),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                accent.withValues(alpha: wash.deepTop),
                accent.withValues(alpha: wash.deepMid),
                accent.withValues(alpha: wash.transparent),
              ],
              stops: [0, wash.deepMidStop, 1],
            ),
          ),
        ),
      );
      final scroll = this.scroll;
      return Stack(
        fit: StackFit.expand,
        children: [
          if (scroll == null)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: wash.deepHeight,
              child: fade,
            )
          else
            AnimatedBuilder(
              animation: scroll,
              child: fade,
              builder: (context, fade) {
                // Pulling past the top leaves the wash where it is.
                final offset = scroll.hasClients
                    ? scroll.offset.clamp(0.0, wash.deepHeight)
                    : 0.0;
                return Positioned(
                  top: -offset,
                  left: 0,
                  right: 0,
                  height: wash.deepHeight,
                  child: fade!,
                );
              },
            ),
          child,
        ],
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: height ?? TempoTokens.size.washHeight,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    accent.withValues(alpha: strength ?? wash.medium),
                    accent.withValues(alpha: wash.transparent),
                  ],
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}
