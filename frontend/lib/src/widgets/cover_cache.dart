import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_cache_manager/file.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// How many cover files the on-disk cache keeps. The default cache manager
/// stops at 200, which a library of a few hundred albums outgrows, so covers
/// would be fetched again as the user scrolls back.
const int coverCacheMaxObjects = 2000;

/// The key of the covers' cache: its folder and metadata file. It is not the
/// default manager's key (`libCachedImageData`), so covers have their own
/// object cap and other images cannot push them out.
const String coverCacheKey = 'tempoCovers';

/// How long a cover stays cached without being shown.
const Duration coverCacheStalePeriod = Duration(days: 30);

/// The settings of the covers' cache.
Config coverCacheConfig() => Config(
  coverCacheKey,
  stalePeriod: coverCacheStalePeriod,
  maxNrOfCacheObjects: coverCacheMaxObjects,
);

final BaseCacheManager _covers = _LazyCacheManager();
BaseCacheManager? _replacement;

/// The cache manager covers are fetched through: one for the whole app, made
/// the first time it fetches or stores a file (see [_LazyCacheManager]).
BaseCacheManager get coverCacheManager => _replacement ?? _covers;

/// Swaps the manager covers use, so tests need neither the disk nor the
/// network. Null puts the real one back.
@visibleForTesting
set coverCacheManager(BaseCacheManager? manager) => _replacement = manager;

/// The covers' [CacheManager], made when it is first used. A cover asks for
/// its manager every time it builds, and a real [CacheManager] opens its
/// database and cache folder as soon as it exists; this one waits until a
/// file is fetched, so building a cover does no disk work and screens that
/// never load a cover (most tests) never touch the platform.
class _LazyCacheManager implements BaseCacheManager {
  CacheManager? _real;

  CacheManager get _manager => _real ??= CacheManager(coverCacheConfig());

  @override
  Future<File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) => _manager.getSingleFile(url, key: key, headers: headers);

  @override
  @Deprecated('Prefer to use the new getFileStream method')
  Stream<FileInfo> getFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) => _manager.getFile(url, key: key, headers: headers);

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) => _manager.getFileStream(
    url,
    key: key,
    headers: headers,
    withProgress: withProgress,
  );

  @override
  Future<FileInfo> downloadFile(
    String url, {
    String? key,
    Map<String, String>? authHeaders,
    bool force = false,
  }) => _manager.downloadFile(
    url,
    key: key,
    authHeaders: authHeaders,
    force: force,
  );

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) => _manager.getFileFromCache(key, ignoreMemCache: ignoreMemCache);

  @override
  Future<FileInfo?> getFileFromMemory(String key) =>
      _manager.getFileFromMemory(key);

  @override
  Future<File> putFile(
    String url,
    Uint8List fileBytes, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) => _manager.putFile(
    url,
    fileBytes,
    key: key,
    eTag: eTag,
    maxAge: maxAge,
    fileExtension: fileExtension,
  );

  @override
  Future<File> putFileStream(
    String url,
    Stream<List<int>> source, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) => _manager.putFileStream(
    url,
    source,
    key: key,
    eTag: eTag,
    maxAge: maxAge,
    fileExtension: fileExtension,
  );

  @override
  Future<void> removeFile(String key) => _manager.removeFile(key);

  @override
  Future<void> emptyCache() => _manager.emptyCache();

  @override
  Future<void> dispose() async => _real?.dispose();
}

/// The widths, in pixels, a cover is decoded at. A cover is decoded at the
/// first step that is at least as wide as it is shown, so covers at similar
/// sizes (the queue, mini player and list rows; the grid cards) share one
/// entry in the image cache instead of each holding a decode of its own.
///
/// Each step is at most twice the one before, so a decode is never far
/// above what was needed.
const List<int> coverDecodeSteps = [96, 192, 384, 512, 768];

/// The pixel width to decode a cover at when it is shown [side] logical pixels
/// wide on a screen of [devicePixelRatio]: the first of [coverDecodeSteps]
/// that is not below the size needed. Above the last step the exact size is
/// used, so a large cover is not blurred.
int coverDecodeWidth(double side, double devicePixelRatio) {
  final needed = side * devicePixelRatio;
  if (!(needed > 0)) return coverDecodeSteps.first;
  if (needed.isInfinite) return coverDecodeSteps.last;
  // Float noise (192.00000000000003) must not push a size up a whole step.
  final px = (needed - _noise).ceil();
  for (final step in coverDecodeSteps) {
    if (px <= step) return step;
  }
  return px;
}

const double _noise = 1e-6;
