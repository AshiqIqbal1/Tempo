/// The widths the server can make a cover at. The first is the stored
/// thumbnail, the others are scaled down from the full cover on demand (the
/// server's `artwork.VariantSteps`, kept in step by a test). A request for a
/// width is snapped up to the next step by the server, and the app only ever
/// asks for a step, so one cover is never cached at a width of every size.
const List<int> coverVariantSteps = [256, 512, 768, 1024, 1536];

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _digits = RegExp(r'^[0-9]+$');

/// The smallest step of [coverVariantSteps] that holds a cover shown [side]
/// logical pixels wide on a screen of [devicePixelRatio]: never fewer pixels
/// than the screen shows. Above the last step the last step is used, so a huge
/// display does not ask for an unbounded download. Anything that is not a size
/// (zero, negative, not a number) gets the first step.
int coverVariantWidth(double side, double devicePixelRatio) {
  final needed = side * devicePixelRatio;
  if (needed.isNaN || needed <= 0) return coverVariantSteps.first;
  if (needed.isInfinite) return coverVariantSteps.last;
  // Float noise (256.00000000000003) must not push a size up a whole step.
  final px = (needed - 1e-6).ceil();
  for (final step in coverVariantSteps) {
    if (px <= step) return step;
  }
  return coverVariantSteps.last;
}

/// The address of the cover [url] names, at the width a cover shown [side]
/// logical pixels wide on a screen of [devicePixelRatio] needs.
///
/// Whichever size the caller named, the display decides: a small slot gets the
/// stored thumbnail, a larger one the step that holds its pixels. A cover is
/// recognised by its address, `/api/v1/art/{hash}` or a track's `/art` route;
/// any other address (an artist photo, a test image, nothing) is returned as
/// it is. The width is part of the address, so every step is its own entry in
/// the image cache and a small one is never served in place of a larger one.
String coverVariantUrl(String url, double side, double devicePixelRatio) =>
    _cover(url, coverVariantWidth(side, devicePixelRatio)) ?? url;

/// The address of the stored thumbnail of the cover [url] names, or [url]
/// itself when it is not a cover.
String coverThumbnailUrl(String url) =>
    _cover(url, coverVariantSteps.first) ?? url;

String? _cover(String url, int step) {
  if (url.isEmpty) return null;
  final Uri uri;
  try {
    uri = Uri.parse(url);
  } on FormatException {
    return null;
  }
  final seg = uri.pathSegments;
  final thumb = step == coverVariantSteps.first;
  // Everything but the size and the width stays as it was.
  final keep = {
    for (final e in uri.queryParameters.entries)
      if (e.key != 'size' && e.key != 'w') e.key: e.value,
  };

  // /api/v1/art/{hash}
  if (seg.length >= 2 &&
      seg[seg.length - 2] == 'art' &&
      _hex64.hasMatch(seg.last)) {
    final query = {...keep, if (thumb) 'size': 'thumb' else 'w': '$step'};
    return _rebuild(uri, seg, query);
  }

  // /tracks/{id}/art and /tracks/{id}/art/thumbnail, with or without /api/v1.
  var end = seg.length;
  if (end >= 1 && seg[end - 1] == 'thumbnail') end--;
  if (end >= 3 &&
      seg[end - 1] == 'art' &&
      seg[end - 3] == 'tracks' &&
      _digits.hasMatch(seg[end - 2]) &&
      (end == seg.length || seg[seg.length - 1] == 'thumbnail')) {
    final path = [...seg.take(end), if (thumb) 'thumbnail'];
    final query = {...keep, if (!thumb) 'w': '$step'};
    return _rebuild(uri, path, query);
  }
  return null;
}

/// [uri] with another path and query. `Uri.replace` cannot drop a query, so
/// the address is built again.
String _rebuild(Uri uri, List<String> segments, Map<String, String> query) =>
    Uri(
      scheme: uri.scheme,
      userInfo: uri.userInfo,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      pathSegments: segments,
      queryParameters: query.isEmpty ? null : query,
    ).toString();
