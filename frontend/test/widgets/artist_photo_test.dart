import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/artist_photo.dart';
import 'package:tempo/src/widgets/cover.dart';

import '../support/screen_harness.dart';

/// The artist photo over the picture the app showed before photos existed.
const _fallbackKey = Key('the-fallback');
const _fallback = ColoredBox(key: _fallbackKey, color: Color(0xFF445566));

Widget _app(Widget child, {CoverImageResolver? resolver}) => CoverImages(
  resolver: resolver ?? TestCovers.resolve,
  child: MaterialApp(
    theme: buildTempoTheme(),
    home: Scaffold(body: Center(child: child)),
  ),
);

Future<void> _show(
  WidgetTester tester,
  String? url, {
  bool circle = true,
  CoverImageResolver? resolver,
}) async {
  setPhone(tester);
  await tester.pumpWidget(
    _app(
      ArtistPhoto(url: url, size: 72, circle: circle, fallback: _fallback),
      resolver: resolver,
    ),
  );
  await TestCovers.settle(tester);
}

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  group('without a photo', () {
    testWidgets('a missing url is the fallback and nothing else', (
      tester,
    ) async {
      await _show(tester, null);
      expect(find.byKey(_fallbackKey), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(ClipOval), findsNothing);
    });

    testWidgets('an empty url is the fallback and nothing else', (
      tester,
    ) async {
      await _show(tester, '');
      expect(find.byKey(_fallbackKey), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('a photo that cannot be had leaves the fallback', (
      tester,
    ) async {
      await _show(tester, 'http://tempo.test/missing/photo');
      expect(find.byKey(_fallbackKey), findsOneWidget);
      expect(find.byType(RawImage), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('with a photo', () {
    testWidgets('the photo replaces the fallback once it has decoded', (
      tester,
    ) async {
      await _show(tester, 'http://tempo.test/api/v1/artist-photos/abc');
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(RawImage), findsOneWidget);
      expect(find.byKey(_fallbackKey), findsNothing);
      expect(tester.getSize(find.byType(ArtistPhoto)), const Size(72, 72));
    });

    testWidgets('the fallback shows while the photo is on its way', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const ArtistPhoto(
            url: 'http://tempo.test/api/v1/artist-photos/abc',
            size: 72,
            fallback: _fallback,
          ),
        ),
      );
      // Decoding is real async work: before it lands there is no frame.
      expect(find.byKey(_fallbackKey), findsOneWidget);
      await TestCovers.settle(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(_fallbackKey), findsNothing);
    });

    testWidgets('it is clipped to a circle, or to the card radius', (
      tester,
    ) async {
      await _show(tester, 'http://tempo.test/api/v1/artist-photos/abc');
      expect(find.byType(ClipOval), findsOneWidget);
      expect(find.byType(ClipRRect), findsNothing);

      await _show(
        tester,
        'http://tempo.test/api/v1/artist-photos/abc',
        circle: false,
      );
      expect(find.byType(ClipRRect), findsOneWidget);
    });

    testWidgets('it decodes at the size it is shown', (tester) async {
      await _show(tester, 'http://tempo.test/api/v1/artist-photos/abc');
      final image = tester.widget<Image>(
        find.byKey(const Key('artist-photo-image')),
      );
      expect(image.image, isA<ResizeImage>());
      final r = image.image as ResizeImage;
      expect(r.width, 144, reason: '72 dp at 2x');
      expect(r.allowUpscaling, isFalse);
    });

    testWidgets('it asks for the url it was given, through the cover images', (
      tester,
    ) async {
      final asked = <String>[];
      await _show(
        tester,
        'http://tempo.test/api/v1/artist-photos/abc',
        resolver: (url) {
          asked.add(url);
          return TestCovers.resolve(url);
        },
      );
      expect(asked, ['http://tempo.test/api/v1/artist-photos/abc']);
    });
  });
}
