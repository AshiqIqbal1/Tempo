import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// Thrown, and swallowed by the cover, when the small version of a cover is
/// not in the cache.
class CoverNotCached implements Exception {
  const CoverNotCached(this.url);

  final String url;

  @override
  String toString() => 'The cover $url is not in the cache';
}

/// The small version of a cover (its thumbnail), read from the covers' cache
/// and never downloaded.
///
/// A cover shown larger than the thumbnail downloads a sharper variant. When
/// the thumbnail is already cached (the rows showed it, or the last visit
/// did) it is drawn under the sharp image at once and the sharp image fades
/// in over it, so the cover is never an empty tile while the download runs.
/// When it is not cached this provider fails and the cover shows its accent
/// tile instead: fetching a thumbnail that the sharp image is about to
/// replace would only add to the bytes of a cold start.
class CoverPreviewProvider extends ImageProvider<CoverPreviewProvider> {
  const CoverPreviewProvider(this.url, this.cacheManager);

  final String url;
  final BaseCacheManager cacheManager;

  @override
  Future<CoverPreviewProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    CoverPreviewProvider key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _codec(decode),
    scale: 1,
    debugLabel: url,
  );

  Future<ui.Codec> _codec(ImageDecoderCallback decode) async {
    final hit = await cacheManager.getFileFromCache(url);
    if (hit == null) throw CoverNotCached(url);
    final bytes = await hit.file.readAsBytes();
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
  }

  @override
  bool operator ==(Object other) =>
      other is CoverPreviewProvider &&
      other.url == url &&
      identical(other.cacheManager, cacheManager);

  @override
  int get hashCode => Object.hash(url, identityHashCode(cacheManager));
}
