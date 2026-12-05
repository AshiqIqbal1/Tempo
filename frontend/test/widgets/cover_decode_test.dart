import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/cover_cache.dart';

import '../support/screen_harness.dart';

/// A cache manager that never touches the disk or the network: it records
/// what it was asked for and has nothing to give.
class _RecordingCacheManager implements BaseCacheManager {
  final asked = <String>[];

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) {
    asked.add(url);
    return const Stream.empty();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Answers the path_provider channel the cache manager asks for its folders,
/// and keeps count of what it was asked. Returns what to undo it with.
const _pathProvider = MethodChannel('plugins.flutter.io/path_provider');

List<String> _fakePathProvider(String dir) {
  final asked = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_pathProvider, (call) async {
        asked.add(call.method);
        return dir;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pathProvider, null),
  );
  return asked;
}

/// Covers with no [CoverImages] above them, as in the app.
Widget _app(Widget child) => MaterialApp(
  theme: buildTempoTheme(),
  home: Scaffold(body: Center(child: child)),
);

void main() {
  setUpAll(loadBundledFonts);

  group('coverDecodeWidth', () {
    test('covers shown at similar sizes share one decode width', () {
      final widths = {
        coverDecodeWidth(56, 3),
        coverDecodeWidth(64, 3),
        coverDecodeWidth(50, 3),
      };
      expect(widths, {192});
    });

    test('the row, queue and mini player covers share a width per device', () {
      // 44, 48 and 52 dp are the queue, mini player and row covers.
      for (final dpr in [3.0, 3.5]) {
        expect(
          {
            coverDecodeWidth(44, dpr),
            coverDecodeWidth(48, dpr),
            coverDecodeWidth(52, dpr),
          },
          hasLength(1),
          reason: 'at $dpr x',
        );
      }
      expect(
        {coverDecodeWidth(44, 2), coverDecodeWidth(48, 2)},
        hasLength(1),
        reason: '44 and 48 dp at 2x',
      );
    });

    test('larger sizes go up to the next step', () {
      expect(coverDecodeWidth(30, 3), 96, reason: '90 px');
      expect(coverDecodeWidth(65, 3), 384, reason: '195 px');
      expect(coverDecodeWidth(100, 3), 384, reason: '300 px');
      expect(coverDecodeWidth(150, 3), 512, reason: '450 px');
      expect(coverDecodeWidth(250, 3), 768, reason: '750 px');
    });

    test('a size that is exactly a step stays on it', () {
      expect(coverDecodeWidth(48, 2), 96);
      expect(coverDecodeWidth(64, 3), 192);
      expect(coverDecodeWidth(128, 3), 384);
      expect(coverDecodeWidth(256, 3), 768);
    });

    test('rounding noise in the pixel size does not jump a step', () {
      expect(coverDecodeWidth(64, 3.0000000000000004), 192);
      expect(coverDecodeWidth(0.1 * 640, 3), 192);
    });

    test('anything above the top step uses the exact size', () {
      expect(coverDecodeWidth(300, 3), 900);
      expect(coverDecodeWidth(400, 2.625), (400 * 2.625).ceil());
      expect(coverDecodeWidth(257, 3), 771, reason: 'just above 768');
    });

    test('is never below the size needed', () {
      for (final dpr in [1.0, 1.5, 2.0, 2.2, 2.625, 3.0, 3.5, 4.0]) {
        for (var side = 1.0; side <= 500; side += 0.5) {
          final needed = side * dpr;
          final w = coverDecodeWidth(side, dpr);
          // A millionth of a pixel is float noise, not a smaller decode.
          expect(
            w,
            greaterThanOrEqualTo(needed - 1e-6),
            reason: '$side dp at $dpr x needs $needed px, got $w',
          );
        }
      }
    });

    test('is always a step of the ladder, or the exact size above it', () {
      for (var side = 1.0; side <= 500; side += 1) {
        final w = coverDecodeWidth(side, 3);
        expect(
          coverDecodeSteps.contains(w) || w == (side * 3).ceil(),
          isTrue,
          reason: '$side dp gave $w',
        );
      }
    });

    test('the ladder is ascending and starts above zero', () {
      expect(coverDecodeSteps.first, greaterThan(0));
      for (var i = 1; i < coverDecodeSteps.length; i++) {
        expect(coverDecodeSteps[i], greaterThan(coverDecodeSteps[i - 1]));
      }
    });

    test('a collapsed or unbounded size does not throw', () {
      expect(coverDecodeWidth(0, 3), coverDecodeSteps.first);
      expect(coverDecodeWidth(double.nan, 3), coverDecodeSteps.first);
      expect(coverDecodeWidth(double.infinity, 3), coverDecodeSteps.last);
    });
  });

  group('the cover cache', () {
    test('holds 2000 covers, kept apart from the default cache', () async {
      final tmp = Directory.systemTemp.createTempSync('tempo_cover_cache_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      _fakePathProvider(tmp.path);

      final config = coverCacheConfig();
      expect(coverCacheMaxObjects, 2000);
      expect(config.maxNrOfCacheObjects, 2000);
      expect(config.maxNrOfCacheObjects, greaterThan(200));
      expect(config.stalePeriod, const Duration(days: 30));
      expect(config.cacheKey, 'tempoCovers');
      expect(config.cacheKey, isNot(DefaultCacheManager.key));

      // Its files live in a folder of their own.
      final probe = await config.fileSystem.createFile('probe');
      expect(probe.parent.path, '${tmp.path}/tempoCovers');
    });

    test(
      'is not the default manager, and is not built until it is used',
      () async {
        final asked = _fakePathProvider('/nowhere');
        final manager = coverCacheManager;
        expect(manager, isNot(isA<DefaultCacheManager>()));
        expect(
          identical(coverCacheManager, manager),
          isTrue,
          reason: 'one only',
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(asked, isEmpty, reason: 'no folder or database was opened');
      },
    );

    test('the manager can be swapped for tests', () {
      final fake = _RecordingCacheManager();
      coverCacheManager = fake;
      addTearDown(() => coverCacheManager = null);
      expect(identical(coverCacheManager, fake), isTrue);
    });
  });

  group('TempoCover with no override', () {
    late _RecordingCacheManager manager;

    setUp(() {
      manager = _RecordingCacheManager();
      coverCacheManager = manager;
      addTearDown(() => coverCacheManager = null);
      imageCache.clear();
      imageCache.clearLiveImages();
    });

    Iterable<ResizeImage> shown(WidgetTester tester) => tester
        .widgetList<Image>(find.byType(Image))
        .map((i) => i.image as ResizeImage);

    testWidgets('loads through the cover cache, not the default one', (
      tester,
    ) async {
      setPhone(tester, dpr: 3);
      await tester.pumpWidget(
        _app(const TempoCover(url: 'http://tempo.test/art/1', size: 52)),
      );
      await tester.pump();

      final image = tester.widget<Image>(find.byType(Image)).image;
      expect(image, isA<ResizeImage>());
      final resize = image as ResizeImage;
      expect(resize.imageProvider, isA<CachedNetworkImageProvider>());
      final provider = resize.imageProvider as CachedNetworkImageProvider;
      expect(identical(provider.cacheManager, manager), isTrue);
      expect(provider.cacheManager, isNot(isA<DefaultCacheManager>()));
      expect(provider.url, 'http://tempo.test/art/1');
      expect(manager.asked, ['http://tempo.test/art/1']);
    });

    testWidgets('decodes at the snapped width and never upscales', (
      tester,
    ) async {
      setPhone(tester, dpr: 3);
      await tester.pumpWidget(
        _app(const TempoCover(url: 'http://tempo.test/art/1', size: 52)),
      );
      final resize = shown(tester).single;
      expect(resize.width, coverDecodeWidth(52, 3));
      expect(resize.width, 192, reason: '156 px needed, next step up');
      expect(resize.height, isNull);
      expect(resize.allowUpscaling, isFalse);
    });

    testWidgets('covers at similar sizes share one memory cache entry', (
      tester,
    ) async {
      setPhone(tester, dpr: 3);
      await tester.pumpWidget(
        _app(
          const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TempoCover(url: 'http://tempo.test/art/1', size: 44),
              TempoCover(url: 'http://tempo.test/art/1', size: 48),
              TempoCover(url: 'http://tempo.test/art/1', size: 52),
            ],
          ),
        ),
      );
      final keys = <Object>{};
      for (final image in shown(tester)) {
        keys.add(await image.obtainKey(ImageConfiguration.empty));
      }
      expect(shown(tester), hasLength(3));
      expect(keys, hasLength(1));
    });

    testWidgets('a cover with no size decodes at the snapped width too', (
      tester,
    ) async {
      setPhone(tester, dpr: 2);
      await tester.pumpWidget(
        _app(
          const SizedBox(
            width: 150,
            height: 150,
            child: TempoCover(url: 'http://tempo.test/art/1'),
          ),
        ),
      );
      expect(shown(tester).single.width, 384, reason: '300 px needed');
    });

    testWidgets('sends the signed-in session along', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const CoverHeaders(
            headers: {'Authorization': 'Bearer abc'},
            child: TempoCover(url: 'http://tempo.test/art/1', size: 52),
          ),
        ),
      );
      final provider =
          shown(tester).single.imageProvider as CachedNetworkImageProvider;
      expect(provider.headers, {'Authorization': 'Bearer abc'});
      expect(identical(provider.cacheManager, manager), isTrue);
    });
  });
}
