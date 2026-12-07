import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:tempo/src/api/cover_variants.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/accent_scope.dart';
import 'package:tempo/src/widgets/cover_cache.dart';
import 'package:tempo/src/widgets/cover_preview.dart';

/// Turns a cover url into an image. The app uses the cached network image,
/// kept in the covers' own cache ([coverCacheManager]); tests and screenshots
/// swap in local images through [CoverImages].
typedef CoverImageResolver = ImageProvider Function(String url);

/// Optional override of how covers are fetched. Without one in the tree,
/// covers come from the network through the on-disk cache, with the
/// signed-in session from [CoverHeaders].
class CoverImages extends InheritedWidget {
  const CoverImages({
    super.key,
    required this.resolver,
    this.previewResolver,
    required super.child,
  });

  final CoverImageResolver resolver;

  /// Where the small version of a cover that is shown larger comes from. Null
  /// has no small version, which is what tests and screenshots want unless
  /// they are about it.
  final CoverImageResolver? previewResolver;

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

  /// The small version of the cover at [url]: from the covers' cache alone in
  /// the app (see [CoverPreviewProvider]), from [previewResolver] under an
  /// override, or none.
  static ImageProvider? resolvePreview(BuildContext context, String url) {
    final scope = context.dependOnInheritedWidgetOfExactType<CoverImages>();
    if (scope != null) return scope.previewResolver?.call(url);
    return CoverPreviewProvider(url, coverCacheManager);
  }

  @override
  bool updateShouldNotify(CoverImages oldWidget) =>
      oldWidget.resolver != resolver ||
      oldWidget.previewResolver != previewResolver;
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

/// How many times too small a cover's art can be for its slot before it is
/// matted instead of stretched, counted on the shorter side of the art in
/// pixels. Up to this, the art fills the slot and is drawn with the smoothest
/// filter; above it, stretching shows.
const double coverSmallArtRatio = 2.0;

/// The most a matted cover is enlarged, in its own pixels.
const double coverMatteScale = 1.5;

/// A square album cover.
///
/// What it asks the server for follows what it shows: the width is the
/// displayed size times the device pixel ratio, taken up to the next step of
/// [coverVariantSteps] (see [coverVariantUrl]), so a small slot gets the
/// stored thumbnail and a large one a variant sharp at its size, whichever
/// size of the cover the caller named. The decode is at that width taken up to
/// the next step of [coverDecodeSteps] (see [coverDecodeWidth]) and never more
/// than the source, so covers at similar sizes share one decode. With no
/// [size] it fills the space its parent gives it and asks for that.
///
/// Until the sharp image has decoded, a cover shows its own accent as a soft
/// gradient tile (a neutral tile when the server sent no usable accent), then fades
/// the image in over it. When the thumbnail of the cover is already in the
/// cache it is drawn over the tile first (see [CoverPreviewProvider]), so the
/// fade runs from the small version to the sharp one. A missing url, a failed
/// download and a source that is not an image keep the tile (or the small
/// version) and add a note icon when there is nothing else to show.
///
/// Art that is genuinely small for its slot (more than [coverSmallArtRatio]
/// times too small on its shorter side) is not stretched into a blur. It is
/// drawn at no more than [coverMatteScale] times its own pixels, at
/// [smallArtAlignment] in the slot, on the cover's accent tile: a crisp
/// picture on a calm colour, which reads as a choice. Art that is up to
/// [coverSmallArtRatio] times too small fills the slot, drawn with the
/// smoothest filter.
class TempoCover extends StatelessWidget {
  const TempoCover({
    super.key,
    required this.url,
    this.accent,
    this.size,
    this.radius,
    this.circle = false,
    this.smallArtAlignment = Alignment.center,
  });

  final String? url;

  /// The track's `accent` field, `#RRGGBB`. Null, missing or unusable gives
  /// the fallback accent.
  final String? accent;
  final double? size;

  /// Corner radius. Defaults to the thumbnail radius.
  final BorderRadius? radius;
  final bool circle;

  /// Where art that is too small for the slot sits in it. A big card with text
  /// over one side puts it on the other.
  final AlignmentGeometry smallArtAlignment;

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
      content = _CoverImage(
        url: u,
        side: side,
        accent: accent,
        alignment: smallArtAlignment,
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

/// The picture of a [TempoCover]: the variant sharp at its size, the small
/// version under it while it loads, and the treatment of art that is too
/// small. It listens to the decoded image itself to learn how many pixels the
/// art really has, which no url can say.
class _CoverImage extends StatefulWidget {
  const _CoverImage({
    required this.url,
    required this.side,
    required this.accent,
    required this.alignment,
  });

  final String url;
  final double side;
  final String? accent;
  final AlignmentGeometry alignment;

  @override
  State<_CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<_CoverImage> {
  late final ImageStreamListener _listener = ImageStreamListener(
    _onImage,
    onError: (error, stack) {},
  );

  ImageProvider? _sharp;
  ImageProvider? _preview;
  ImageStream? _stream;

  /// The size in pixels of the sharp image as decoded. The decode is never
  /// above the art (no upscaling), so a size below what the slot needs is the
  /// art's own size.
  Size? _decoded;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(_CoverImage old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url || old.side != widget.side) _resolve();
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  void _resolve() {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final target = coverVariantUrl(widget.url, widget.side, dpr);
    final thumb = coverThumbnailUrl(widget.url);
    _sharp = ResizeImage(
      CoverImages.resolve(context, target),
      width: coverDecodeWidth(widget.side, dpr),
      allowUpscaling: false,
    );
    // The thumbnail is its own sharp image when that is all the slot needs.
    _preview = target == thumb
        ? null
        : CoverImages.resolvePreview(context, thumb);

    final stream = _sharp!.resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = stream..addListener(_listener);
  }

  void _onImage(ImageInfo info, bool synchronousCall) {
    final size = Size(
      info.image.width.toDouble(),
      info.image.height.toDouble(),
    );
    if (size == _decoded) return;
    setState(() => _decoded = size);
  }

  @override
  Widget build(BuildContext context) {
    final side = widget.side;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decoded = _decoded;
    var matte = false;
    var smooth = false;
    var art = side;
    if (decoded != null) {
      final shorter = math.min(decoded.width, decoded.height);
      final ratio = side * dpr / shorter;
      matte = ratio > coverSmallArtRatio;
      smooth = ratio > 1 && !matte;
      if (matte) art = shorter * coverMatteScale / dpr;
    }

    return Image(
      image: _sharp!,
      fit: BoxFit.cover,
      width: art,
      height: art,
      filterQuality: smooth ? FilterQuality.high : FilterQuality.medium,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      frameBuilder: (context, child, frame, wasSynchronous) {
        final shown = matte ? _matted(child) : child;
        if (wasSynchronous) return shown;
        if (frame == null) return _below(note: false);
        return CoverFadeIn(
          fade: context.motion(TempoTokens.motion.coverFade),
          below: _below(note: false),
          child: shown,
        );
      },
      errorBuilder: (context, error, stack) => _below(note: true),
    );
  }

  /// The art on the accent tile, for art that is too small to fill the slot.
  Widget _matted(Widget art) => SizedBox.square(
    dimension: widget.side,
    child: Stack(
      children: [
        Positioned.fill(
          child: _Placeholder(
            tileKey: const Key('cover-matte'),
            side: widget.side,
            accent: widget.accent,
          ),
        ),
        Align(alignment: widget.alignment, child: art),
      ],
    ),
  );

  /// What shows until the sharp image has arrived, or when it cannot: the
  /// accent tile, with the small version over it when the cache has one. With
  /// [note] set (the download failed) a note icon marks a cover that has
  /// neither.
  Widget _below({required bool note}) {
    final tile = _Placeholder(
      side: widget.side,
      accent: widget.accent,
      icon: note && _preview == null,
    );
    final preview = _preview;
    if (preview == null) return tile;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        tile,
        Positioned.fill(
          child: Image(
            image: preview,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.high,
            gaplessPlayback: true,
            excludeFromSemantics: true,
            // Nothing is drawn, and nothing is keyed, until it has decoded.
            frameBuilder: (context, child, frame, wasSynchronous) =>
                frame == null && !wasSynchronous
                ? const SizedBox.shrink()
                : KeyedSubtree(key: const Key('cover-preview'), child: child),
            errorBuilder: (context, error, stack) =>
                note ? _Note(side: widget.side) : const SizedBox.shrink(),
          ),
        ),
      ],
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
/// brighter at the top left. Without a usable accent it is the neutral
/// surface tile instead, never the fallback accent.
class _Placeholder extends StatelessWidget {
  const _Placeholder({
    this.tileKey,
    required this.side,
    this.accent,
    this.icon = false,
  });

  /// The key of the tile; the loading tile's own when null.
  final Key? tileKey;
  final double side;
  final String? accent;
  final bool icon;

  @override
  Widget build(BuildContext context) {
    const w = TempoTokens.wash;
    final c = context.colors;
    final tint = accentFor(accent);
    // A cover with no usable accent gets the app's neutral tile. The fallback
    // accent is orange, which is right for the app's controls but not for a
    // picture that is still loading.
    final List<Color> colors = tint.isFallback
        ? [c.surface2, c.surface1]
        : [
            Color.alphaBlend(
              tint.color.withValues(alpha: w.coverTileTop),
              c.bg,
            ),
            Color.alphaBlend(
              tint.color.withValues(alpha: w.coverTileBottom),
              c.bg,
            ),
          ];
    return DecoratedBox(
      key: tileKey ?? const Key('cover-placeholder'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
      ),
      child: SizedBox.square(
        dimension: side,
        child: icon ? _Note(side: side) : null,
      ),
    );
  }
}

/// The note icon of a cover that has nothing to show.
class _Note extends StatelessWidget {
  const _Note({required this.side});

  final double side;

  @override
  Widget build(BuildContext context) {
    const z = TempoTokens.size;
    final glyph = side * z.placeholderIconFraction;
    return Center(
      child: Icon(
        Icons.music_note_rounded,
        color: context.colors.text.withValues(alpha: TempoTokens.wash.tintMini),
        size: glyph < z.iconState ? glyph : z.iconState,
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
