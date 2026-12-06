import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// A cover whose url the test can read back from the image it was given, with
/// pixels the test chose.
class UrlImage extends ImageProvider<UrlImage> {
  const UrlImage(this.url, this.bytes);

  final String url;
  final Uint8List bytes;

  @override
  Future<UrlImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(UrlImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: ui.ImmutableBuffer.fromUint8List(bytes).then(decode),
        scale: 1,
      );

  @override
  bool operator ==(Object other) => other is UrlImage && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

/// A square PNG of [px] by [px] pixels with detail in it.
Future<Uint8List> squarePng(int px, {ui.Size? size}) async {
  final w = size?.width ?? px.toDouble();
  final h = size?.height ?? px.toDouble();
  final rec = ui.PictureRecorder();
  final canvas = ui.Canvas(rec);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w, h),
    ui.Paint()
      ..shader = ui.Gradient.linear(ui.Offset.zero, ui.Offset(w, h), [
        const ui.Color(0xFF3FD6D3),
        const ui.Color(0xFF1B2A6B),
      ]),
  );
  for (var i = 0; i < 8; i++) {
    canvas.drawLine(
      ui.Offset(0, h * i / 8),
      ui.Offset(w, h * (8 - i) / 8),
      ui.Paint()
        ..color = const ui.Color(0xFFFFFFFF)
        ..strokeWidth = 2,
    );
  }
  final img = await rec.endRecording().toImage(w.round(), h.round());
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

/// A resolver for `CoverImages` that gives every cover the same picture and
/// remembers which urls were asked for, in order.
class CoverProbe {
  CoverProbe(this.bytes);

  final Uint8List bytes;
  final List<String> asked = [];

  ImageProvider resolve(String url) {
    asked.add(url);
    return UrlImage(url, bytes);
  }
}

/// The widths in a cover url made by the app: `?w=` for a variant, 256 for
/// the thumbnail forms.
int? widthOfCoverUrl(String url) {
  final u = Uri.parse(url);
  final w = u.queryParameters['w'];
  if (w != null) return int.parse(w);
  if (u.queryParameters['size'] == 'thumb' ||
      u.path.endsWith('/art/thumbnail')) {
    return 256;
  }
  return null;
}

/// The smallest step of the server's ladder that holds [px] pixels.
int stepFor(num px) {
  const steps = [256, 512, 768, 1024, 1536];
  for (final s in steps) {
    if (px <= s + 1e-6) return s;
  }
  return steps.last;
}

/// A cover cache that knows a few urls and decides when the rest arrive. It
/// never touches the disk through the real manager or the network.
class FakeCoverCache implements BaseCacheManager {
  FakeCoverCache(this._files);

  /// url -> file already in the cache.
  final Map<String, FileInfo> _files;

  /// Urls the app asked to download, in order (a cache hit is not one).
  final List<String> downloads = [];

  /// Urls the app looked up in the cache only.
  final List<String> lookups = [];

  final Map<String, Completer<FileInfo>> _pending = {};

  /// Lets the download of [url] finish with [file].
  void finish(String url, FileInfo file) => _pending[url]!.complete(file);

  /// Makes the download of [url] fail.
  void fail(String url) =>
      _pending[url]!.completeError(StateError('no network for $url'));

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) {
    downloads.add(url);
    final hit = _files[url];
    if (hit != null) return Stream.value(hit);
    final c = _pending.putIfAbsent(url, Completer<FileInfo>.new);
    return Stream.fromFuture(c.future);
  }

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    lookups.add(key);
    return _files[key];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
