import 'dart:io' as io;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/cover_cache.dart';

import '../support/cover_probe.dart';
import '../support/screen_harness.dart';

const _hash =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const _thumbUrl = 'http://tempo.test/api/v1/art/$_hash?size=thumb';
const _fullUrl = 'http://tempo.test/api/v1/art/$_hash?size=full';

Widget _app(Widget child, {CoverProbe? probe, bool motion = true}) {
  final page = MaterialApp(
    theme: buildTempoTheme(motion: motion),
    home: Scaffold(body: Center(child: child)),
  );
  return probe == null
      ? page
      : CoverImages(resolver: probe.resolve, child: page);
}

/// Lets real work (file reads, decodes) finish until [done] holds, for up to
/// three seconds of real time.
Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 60 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  late Uint8List big, small, tiny, px200, px150, wide120;
  late io.Directory tmp;
  late FileInfo thumbFile, sharpFile;

  setUpAll(() async {
    await loadBundledFonts();
    big = await squarePng(1024);
    small = await squarePng(256);
    tiny = await squarePng(100);
    px200 = await squarePng(200);
    px150 = await squarePng(150);
    wide120 = await squarePng(0, size: const ui.Size(120, 60));
    TestWidgetsFlutterBinding.ensureInitialized();
    tmp = io.Directory.systemTemp.createTempSync('tempo_cover_sharp_');
    // The cache manager's file system asks path_provider for its folder.
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => tmp.path);
    final fs = IOFileSystem('covers');
    final t = await fs.createFile('thumb.png');
    await t.writeAsBytes(small);
    final s = await fs.createFile('sharp.png');
    await s.writeAsBytes(big);
    final far = DateTime.now().add(const Duration(days: 30));
    thumbFile = FileInfo(t, FileSource.Cache, far, _thumbUrl);
    sharpFile = FileInfo(s, FileSource.Online, far, _fullUrl);
  });

  tearDownAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    tmp.deleteSync(recursive: true);
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  group('the size a cover asks for follows the size it is shown at', () {
    for (final dpr in [2.0, 2.625, 2.8125, 3.0, 3.5]) {
      for (final side in [44.0, 52.0, 150.0, 250.0, 328.0]) {
        testWidgets('$side dp at $dpr x', (tester) async {
          final probe = CoverProbe(big);
          setPhone(tester, dpr: dpr);
          await tester.pumpWidget(
            _app(
              TempoCover(url: _thumbUrl, size: side),
              probe: probe,
            ),
          );
          expect(probe.asked, hasLength(1));
          expect(
            widthOfCoverUrl(probe.asked.single),
            stepFor((side * dpr).ceil()),
            reason: '$side dp at $dpr x needs ${(side * dpr).ceil()} px',
          );
          await TestCovers.settle(tester);
        });
      }
    }

    testWidgets('a cover with no size asks for the room its parent gives it', (
      tester,
    ) async {
      final probe = CoverProbe(big);
      setPhone(tester, dpr: 2.8125);
      await tester.pumpWidget(
        _app(
          const SizedBox(
            width: 352,
            height: 196,
            child: TempoCover(url: _thumbUrl),
          ),
          probe: probe,
        ),
      );
      expect(widthOfCoverUrl(probe.asked.single), 1024);
      await TestCovers.settle(tester);
    });

    testWidgets('whatever size the caller named, the display decides', (
      tester,
    ) async {
      // A caller that passes the full-size url for a small slot does not
      // download a full cover for it, and one that passes the thumbnail for a
      // big slot does not stretch it.
      final probe = CoverProbe(big);
      setPhone(tester, dpr: 3);
      await tester.pumpWidget(
        _app(
          const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TempoCover(url: _fullUrl, size: 52),
              TempoCover(url: _thumbUrl, size: 150),
            ],
          ),
          probe: probe,
        ),
      );
      expect(probe.asked.map(widthOfCoverUrl), [256, 512]);
      await TestCovers.settle(tester);
    });

    testWidgets('an address that is not a cover is asked for as it is', (
      tester,
    ) async {
      final probe = CoverProbe(big);
      setPhone(tester, dpr: 3);
      await tester.pumpWidget(
        _app(const TempoCover(url: 'http://x/a', size: 150), probe: probe),
      );
      expect(probe.asked, ['http://x/a']);
      await TestCovers.settle(tester);
    });

    testWidgets('shown larger later, it asks again and drops the small one', (
      tester,
    ) async {
      final probe = CoverProbe(big);
      setPhone(tester, dpr: 3);
      await tester.pumpWidget(
        _app(const TempoCover(url: _thumbUrl, size: 52), probe: probe),
      );
      await TestCovers.settle(tester);
      expect(probe.asked.map(widthOfCoverUrl), [256]);

      await tester.pumpWidget(
        _app(const TempoCover(url: _thumbUrl, size: 150), probe: probe),
      );
      await TestCovers.settle(tester);
      expect(probe.asked.map(widthOfCoverUrl), [256, 512]);
      final shown =
          tester.widget<Image>(find.byType(Image).first).image as ResizeImage;
      expect(widthOfCoverUrl((shown.imageProvider as UrlImage).url), 512);
    });

    testWidgets('on the real path the sharp variant is what is downloaded', (
      tester,
    ) async {
      final cache = FakeCoverCache({});
      coverCacheManager = cache;
      addTearDown(() => coverCacheManager = null);
      setPhone(tester, dpr: 2.8125);
      await tester.pumpWidget(
        _app(const TempoCover(url: _thumbUrl, size: 150)),
      );
      await tester.pump();
      expect(cache.downloads, ['http://tempo.test/api/v1/art/$_hash?w=512']);
      final shown =
          tester.widget<Image>(find.byType(Image).first).image as ResizeImage;
      expect(shown.imageProvider, isA<CachedNetworkImageProvider>());
    });
  });

  group('a small version in the cache shows while the sharp one arrives', () {
    late FakeCoverCache cache;

    void useCache(Map<String, FileInfo> cached) {
      cache = FakeCoverCache(cached);
      coverCacheManager = cache;
      addTearDown(() => coverCacheManager = null);
    }

    bool shown(Finder f) => f.evaluate().isNotEmpty;

    const sharpUrl = 'http://tempo.test/api/v1/art/$_hash?w=512';
    final preview = find.byKey(const Key('cover-preview'));
    final fade = find.byKey(const Key('cover-fade'));
    final tile = find.byKey(const Key('cover-placeholder'));
    final note = find.byIcon(Icons.music_note_rounded);

    testWidgets('the cached thumbnail is drawn at once, then fades to sharp', (
      tester,
    ) async {
      useCache({_thumbUrl: thumbFile});
      setPhone(tester, dpr: 2.8125);
      await tester.pumpWidget(
        _app(const TempoCover(url: _thumbUrl, size: 150, accent: '#3FD6D3')),
      );
      await pumpUntil(tester, () => shown(preview));

      // The small version is up, over the accent tile, and cost nothing: it
      // was read from the cache, not downloaded.
      expect(preview, findsOneWidget);
      expect(tile, findsOneWidget);
      expect(cache.lookups, contains(_thumbUrl));
      expect(cache.downloads, [sharpUrl]);

      // The sharp one lands: it fades in over the small one.
      cache.finish(sharpUrl, sharpFile);
      await pumpUntil(tester, () => shown(fade));
      expect(tester.widget<Opacity>(fade).opacity, lessThan(1));
      expect(preview, findsOneWidget);

      // When the fade is over only the sharp image is left.
      await tester.pump(TempoTokens.motion.coverFade);
      await tester.pump();
      expect(preview, findsNothing);
      expect(tile, findsNothing);
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('with nothing cached it shows the tile and downloads only the '
        'sharp one', (tester) async {
      useCache({});
      setPhone(tester, dpr: 2.8125);
      await tester.pumpWidget(
        _app(const TempoCover(url: _thumbUrl, size: 150, accent: '#3FD6D3')),
      );
      await TestCovers.settle(tester);
      expect(preview, findsNothing);
      expect(tile, findsOneWidget);
      expect(note, findsNothing);
      expect(cache.downloads, [sharpUrl], reason: 'no thumbnail download');

      cache.finish(sharpUrl, sharpFile);
      await pumpUntil(tester, () => shown(fade));
      await tester.pump(TempoTokens.motion.coverFade);
      await tester.pump();
      expect(tile, findsNothing);
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('a failed download keeps the small version, with no icon', (
      tester,
    ) async {
      useCache({_thumbUrl: thumbFile});
      setPhone(tester, dpr: 2.8125);
      await tester.pumpWidget(
        _app(const TempoCover(url: _thumbUrl, size: 150)),
      );
      await pumpUntil(tester, () => shown(preview));
      cache.fail(sharpUrl);
      await TestCovers.settle(tester);
      await TestCovers.settle(tester);
      expect(preview, findsOneWidget);
      expect(note, findsNothing);
    });

    testWidgets(
      'a failed download with nothing cached is the tile and a note',
      (tester) async {
        useCache({});
        setPhone(tester, dpr: 2.8125);
        await tester.pumpWidget(
          _app(const TempoCover(url: _thumbUrl, size: 150)),
        );
        await TestCovers.settle(tester);
        cache.fail(sharpUrl);
        await pumpUntil(tester, () => shown(note));
        expect(preview, findsNothing);
        expect(tile, findsOneWidget);
        expect(note, findsOneWidget);
      },
    );

    testWidgets('a cover that already asks for the thumbnail has no second '
        'layer and no lookup', (tester) async {
      useCache({_thumbUrl: thumbFile});
      setPhone(tester, dpr: 2.8125);
      await tester.pumpWidget(_app(const TempoCover(url: _thumbUrl, size: 52)));
      await TestCovers.settle(tester);
      expect(preview, findsNothing);
      expect(cache.lookups, isEmpty);
      expect(cache.downloads, [_thumbUrl]);
    });

    testWidgets('with Motion off the sharp image replaces the small one', (
      tester,
    ) async {
      useCache({_thumbUrl: thumbFile});
      setPhone(tester, dpr: 2.8125);
      await tester.pumpWidget(
        _app(const TempoCover(url: _thumbUrl, size: 150), motion: false),
      );
      await pumpUntil(tester, () => shown(preview));
      cache.finish(sharpUrl, sharpFile);
      await pumpUntil(tester, () => !shown(preview));
      expect(fade, findsNothing);
      expect(preview, findsNothing);
      expect(find.byType(Image), findsOneWidget);
    });
  });

  group('art too small for its slot is matted, not stretched', () {
    // 150 dp at 2x needs 300 px.
    Future<CoverProbe> show(
      WidgetTester tester,
      Uint8List png, {
      double size = 150,
      bool circle = false,
      AlignmentGeometry alignment = Alignment.center,
    }) async {
      final probe = CoverProbe(png);
      setPhone(tester, dpr: 2);
      await tester.pumpWidget(
        _app(
          TempoCover(
            url: _thumbUrl,
            size: size,
            accent: '#3FD6D3',
            circle: circle,
            smallArtAlignment: alignment,
          ),
          probe: probe,
        ),
      );
      await TestCovers.settle(tester);
      await tester.pump(TempoTokens.motion.coverFade);
      return probe;
    }

    Size shownSize(WidgetTester tester) =>
        tester.getSize(find.byType(RawImage).first);

    testWidgets('art that covers the slot fills it, as before', (tester) async {
      await show(tester, big);
      expect(find.byKey(const Key('cover-matte')), findsNothing);
      expect(shownSize(tester), const Size(150, 150));
      expect(
        tester.widget<Image>(find.byType(Image).first).filterQuality,
        FilterQuality.medium,
      );
    });

    testWidgets('art up to twice too small is stretched, with the smoothest '
        'filter', (tester) async {
      // 200 px for 300 px needed: 1.5x.
      await show(tester, px200);
      expect(find.byKey(const Key('cover-matte')), findsNothing);
      expect(shownSize(tester), const Size(150, 150));
      expect(
        tester.widget<Image>(find.byType(Image).first).filterQuality,
        FilterQuality.high,
      );
    });

    testWidgets('exactly twice too small is still stretched', (tester) async {
      await show(tester, px150);
      expect(find.byKey(const Key('cover-matte')), findsNothing);
      expect(shownSize(tester), const Size(150, 150));
    });

    testWidgets('more than twice too small sits on its accent tile, at most '
        '1.5x its own pixels', (tester) async {
      // 100 px for 300 px needed: 3x.
      await show(tester, tiny);
      expect(find.byKey(const Key('cover-matte')), findsOneWidget);
      // 100 px at 1.5x is 150 px, 75 dp at 2x.
      expect(shownSize(tester), const Size(75, 75));
      final slot = tester.getRect(find.byType(TempoCover));
      final art = tester.getRect(find.byType(RawImage).first);
      expect(art.center, slot.center);
      expect(
        slot.size,
        const Size(150, 150),
        reason: 'the slot keeps its size',
      );
      expect(find.byKey(const Key('cover-placeholder')), findsNothing);
    });

    testWidgets('the tile is the cover accent, like the loading tile', (
      tester,
    ) async {
      await show(tester, tiny);
      final box = tester.widget<DecoratedBox>(
        find.byKey(const Key('cover-matte')),
      );
      final g = (box.decoration as BoxDecoration).gradient! as LinearGradient;
      expect(
        g.colors.first,
        Color.alphaBlend(
          const Color(
            0xFF3FD6D3,
          ).withValues(alpha: TempoTokens.wash.coverTileTop),
          TempoTokens.colors.bg,
        ),
      );
    });

    testWidgets('a round cover is matted inside the circle', (tester) async {
      await show(tester, tiny, circle: true);
      expect(find.byKey(const Key('cover-matte')), findsOneWidget);
      expect(find.byType(ClipOval), findsOneWidget);
    });

    testWidgets('the art can sit toward the end of the slot', (tester) async {
      await show(tester, tiny, alignment: AlignmentDirectional.centerEnd);
      final slot = tester.getRect(find.byType(TempoCover));
      final art = tester.getRect(find.byType(RawImage).first);
      expect(art.right, lessThanOrEqualTo(slot.right));
      expect(art.center.dx, greaterThan(slot.center.dx));
      expect(art.center.dy, slot.center.dy);
    });

    testWidgets('art that is not square keeps its shape in the matte', (
      tester,
    ) async {
      await show(tester, wide120);
      expect(find.byKey(const Key('cover-matte')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a small slot never mattes, whatever the art', (tester) async {
      // 52 dp at 2x needs 104 px; 100 px is fine.
      await show(tester, tiny, size: 52);
      expect(find.byKey(const Key('cover-matte')), findsNothing);
    });
  });
}
