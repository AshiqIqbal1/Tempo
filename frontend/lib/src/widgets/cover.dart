import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/accent_scope.dart';
import 'package:tempo/src/widgets/cover_cache.dart';

/// Turns a cover url into an image. The app uses the cached network image,
/// kept in the covers' own cache ([coverCacheManager]); tests and screenshots
/// swap in local images through [CoverImages].
typedef CoverImageResolver = ImageProvider Function(String url);

/// Optional override of how covers are fetched. Without one in the tree,
/// covers come from the network through the on-disk cache, with the
/// signed-in session from [CoverHeaders].
class CoverImages extends InheritedWidget {
  const CoverImages({super.key, required this.resolver, required super.child});

  final CoverImageResolver resolver;

  static ImageProvider resolve(BuildContext context, String url) {
    final scope = context.dependOnInheritedWidgetOfExactType<CoverImages>();
    if (scope != null) return scope.resolver(url);
    final headers = CoverHeaders.of(context);
    return CachedNetworkImageProvider(
      url,
      headers: headers.isEmpty ? null : headers,
      cacheManager: coverCacheManager,
    );
  }

  @override
  bool updateShouldNotify(CoverImages oldWidget) =>
      oldWidget.resolver != resolver;
}

/// The request headers every cover download carries: the signed-in session.
/// The app puts this above its navigator, so covers on pushed screens have it
/// too.
class CoverHeaders extends InheritedWidget {
  const CoverHeaders({super.key, required this.headers, required super.child});

  final Map<String, String> headers;

  /// The headers in force here, or none outside the app.
  static Map<String, String> of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CoverHeaders>()?.headers ??
      const {};

  @override
  bool updateShouldNotify(CoverHeaders oldWidget) =>
      !mapEquals(oldWidget.headers, headers);
}

/// A square album cover.
///
/// The image is decoded at about the size it is shown, not at full size, so a
/// grid of covers does not hold a grid of full-resolution bitmaps. The width
/// is the displayed size times the device pixel ratio, taken up to the next
/// step of [coverDecodeSteps] (see [coverDecodeWidth]) and never more than the
/// source, so covers at similar sizes share one decode. With no [size] it
/// fills the space its parent gives it and decodes for that.
///
/// Until the image has decoded, a cover shows its own accent as a soft
/// gradient tile (the fallback accent when the server sent none), then fades
/// the image in over it. A missing url, a failed download and a source that
/// is not an image keep that tile and add a note icon.
class TempoCover extends StatelessWidget {
  const TempoCover({
    super.key,
    required this.url,
    this.accent,
    this.size,
    this.radius,
    this.circle = false,
  });

  final String? url;

  /// The track's `accent` field, `#RRGGBB`. Null, missing or unusable gives
  /// the fallback accent.
  final String? accent;
  final double? size;

  /// Corner radius. Defaults to the thumbnail radius.
  final BorderRadius? radius;
  final bool circle;

  @override
  Widget build(BuildContext context) {
    final side = size;
    if (side != null) {
      return SizedBox.square(dimension: side, child: _cover(context, side));
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : constraints.hasBoundedHeight
            ? constraints.maxHeight
            : TempoTokens.size.cardCover;
        return _cover(context, w);
      },
    );
  }

  Widget _cover(BuildContext context, double side) {
    final u = url;
    final Widget content;
    if (u == null || u.isEmpty) {
      content = _Placeholder(side: side, accent: accent, icon: true);
    } else {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      content = Image(
        image: ResizeImage(
          CoverImages.resolve(context, u),
          width: coverDecodeWidth(side, dpr),
          allowUpscaling: false,
        ),
        fit: BoxFit.cover,
        width: side,
        height: side,
        gaplessPlayback: true,
        excludeFromSemantics: true,
        frameBuilder: (context, child, frame, wasSynchronous) {
          if (wasSynchronous) return child;
          if (frame == null) return _Placeholder(side: side, accent: accent);
          return CoverFadeIn(
            fade: context.motion(TempoTokens.motion.coverFade),
            below: _Placeholder(side: side, accent: accent),
            child: child,
          );
        },
        errorBuilder: (context, error, stack) =>
            _Placeholder(side: side, accent: accent, icon: true),
      );
    }
    return circle
        ? ClipOval(child: content)
        : ClipRRect(
            borderRadius: radius ?? TempoTokens.radius.thumbAll,
            child: content,
          );
  }
}

/// The image over its tile. It fades in over [fade]; when that is zero (Motion
/// off, or Remove animations on) the image simply replaces the tile.
class CoverFadeIn extends StatelessWidget {
  const CoverFadeIn({
    super.key,
    required this.fade,
    required this.below,
    required this.child,
  });

  final Duration fade;
  final Widget below;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (fade == Duration.zero) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: fade,
      curve: Curves.easeOut,
      child: child,
      builder: (context, t, child) => t >= 1
          ? child!
          : Stack(
              fit: StackFit.passthrough,
              children: [
                below,
                Opacity(key: const Key('cover-fade'), opacity: t, child: child),
              ],
            ),
    );
  }
}

/// The accent tile: the cover's accent over the page colour, a little
/// brighter at the top left.
class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.side, this.accent, this.icon = false});

  final double side;
  final String? accent;
  final bool icon;

  @override
  Widget build(BuildContext context) {
    const z = TempoTokens.size;
    const w = TempoTokens.wash;
    final c = context.colors;
    final tint = accentFor(accent);
    final glyph = side * z.placeholderIconFraction;
    return DecoratedBox(
      key: const Key('cover-placeholder'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
              tint.color.withValues(alpha: w.coverTileTop),
              c.bg,
            ),
            Color.alphaBlend(
              tint.color.withValues(alpha: w.coverTileBottom),
              c.bg,
            ),
          ],
        ),
      ),
      child: SizedBox.square(
        dimension: side,
        child: icon
            ? Center(
                child: Icon(
                  Icons.music_note_rounded,
                  color: c.text.withValues(alpha: w.tintMini),
                  size: glyph < z.iconState ? glyph : z.iconState,
                ),
              )
            : null,
      ),
    );
  }
}

/// Up to four covers in a 2 by 2 grid, for playlists.
class TempoMosaic extends StatelessWidget {
  const TempoMosaic({
    super.key,
    required this.urls,
    required this.size,
    this.radius,
  });

  final List<String?> urls;
  final double size;
  final BorderRadius? radius;

  @override
  Widget build(BuildContext context) {
    final cells = [
      for (var i = 0; i < 4; i++) i < urls.length ? urls[i] : null,
    ];
    final half = size / 2;
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: radius ?? TempoTokens.radius.cardAll,
        child: Column(
          children: [
            for (var row = 0; row < 2; row++)
              Row(
                children: [
                  for (var col = 0; col < 2; col++)
                    TempoCover(
                      url: cells[row * 2 + col],
                      size: half,
                      radius: BorderRadius.zero,
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
