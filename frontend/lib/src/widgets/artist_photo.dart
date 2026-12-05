import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';

/// An artist's photo, drawn over the picture the app showed before photos
/// existed.
///
/// With no [url] it is exactly [fallback]. With one, [fallback] stays in place
/// until the photo has decoded, then the photo fades in over it, and if the
/// photo cannot be had (the download failed, or the bytes are not an image)
/// [fallback] stays. So a server without photos, an artist without one and a
/// photo that does not load all look the way the app always looked.
///
/// The photo is decoded at the size it is shown, like a cover. It is clipped
/// to a circle, or to [radius] when [circle] is false. The request carries the
/// signed-in session through [CoverHeaders], and tests swap the image source
/// through [CoverImages], as for covers.
class ArtistPhoto extends StatelessWidget {
  const ArtistPhoto({
    super.key,
    required this.url,
    required this.size,
    required this.fallback,
    this.circle = true,
    this.radius,
  });

  /// The photo's address, or null for an artist without one.
  final String? url;
  final double size;

  /// What shows without a photo. It should be [size] square.
  final Widget fallback;
  final bool circle;

  /// Corner radius when [circle] is false. Defaults to the card radius.
  final BorderRadius? radius;

  @override
  Widget build(BuildContext context) {
    final u = url;
    if (u == null || u.isEmpty) return fallback;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final image = Image(
      key: const Key('artist-photo-image'),
      image: ResizeImage(
        CoverImages.resolve(context, u),
        width: (size * dpr).ceil(),
        allowUpscaling: false,
      ),
      fit: BoxFit.cover,
      width: size,
      height: size,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      frameBuilder: (context, child, frame, wasSynchronous) {
        if (wasSynchronous) return child;
        if (frame == null) return fallback;
        return CoverFadeIn(
          fade: context.motion(TempoTokens.motion.coverFade),
          below: fallback,
          child: child,
        );
      },
      errorBuilder: (context, error, stack) => fallback,
    );
    return SizedBox.square(
      dimension: size,
      child: circle
          ? ClipOval(child: image)
          : ClipRRect(
              borderRadius: radius ?? TempoTokens.radius.cardAll,
              child: image,
            ),
    );
  }
}
