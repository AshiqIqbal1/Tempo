import 'dart:async';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/artist_photo.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/track_row.dart';

import '../support/screen_harness.dart';

/// An image that never arrives: the phone on a slow connection.
class _NeverImage extends ImageProvider<_NeverImage> {
  const _NeverImage();

  @override
  Future<_NeverImage> obtainKey(ImageConfiguration c) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_NeverImage key, ImageDecoderCallback d) =>
      OneFrameImageStreamCompleter(Completer<ImageInfo>().future);

  @override
  bool operator ==(Object other) => other is _NeverImage;

  @override
  int get hashCode => 1;
}

/// An image whose download fails.
class _FailingImage extends ImageProvider<_FailingImage> {
  const _FailingImage();

  @override
  Future<_FailingImage> obtainKey(ImageConfiguration c) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_FailingImage key, ImageDecoderCallback d) =>
      OneFrameImageStreamCompleter(
        Future<ImageInfo>.error(Exception('offline')),
      );

  @override
  bool operator ==(Object other) => other is _FailingImage;

  @override
  int get hashCode => 2;
}

Widget _app(Widget child, CoverImageResolver resolver) => CoverImages(
  resolver: resolver,
  child: MaterialApp(
    theme: buildTempoTheme(),
    home: Scaffold(body: Center(child: child)),
  ),
);

List<Color> _tile(WidgetTester tester, [Finder? from]) {
  final box = tester.widget<DecoratedBox>(
    find.descendant(
      of: from ?? find.byType(Scaffold),
      matching: find.byKey(const Key('cover-placeholder')),
    ),
  );
  return ((box.decoration as BoxDecoration).gradient! as LinearGradient).colors;
}

Color _over(Color accent, double alpha) =>
    Color.alphaBlend(accent.withValues(alpha: alpha), TempoTokens.colors.bg);

/// True when the tile is the orange fallback wash.
bool _isOrange(List<Color> tile) =>
    tile.first == _over(TempoTokens.colors.fallbackAccent, 0.72) ||
    tile.last == _over(TempoTokens.colors.fallbackAccent, 0.38);

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  // Covers whose accent is missing or unusable: the server sent none, the
  // value is malformed, or it is grey or near-black.
  const unusable = <String?>[null, '', 'nope', '#808080', '#050505'];

  for (final accent in unusable) {
    group('a cover with accent ${accent ?? 'null'}', () {
      testWidgets('loading: the neutral tile, not the orange fallback', (
        tester,
      ) async {
        setPhone(tester);
        await tester.pumpWidget(
          _app(
            TempoCover(url: 'http://x/a', size: 100, accent: accent),
            (_) => const _NeverImage(),
          ),
        );
        await tester.pump(const Duration(seconds: 2));
        final tile = _tile(tester);
        expect(_isOrange(tile), isFalse);
        expect(tile, [
          TempoTokens.colors.surface2,
          TempoTokens.colors.surface1,
        ]);
      });

      testWidgets('failed: the neutral tile with the note icon', (
        tester,
      ) async {
        setPhone(tester);
        await tester.pumpWidget(
          _app(
            TempoCover(url: 'http://x/a', size: 100, accent: accent),
            (_) => const _FailingImage(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
        final tile = _tile(tester);
        expect(_isOrange(tile), isFalse);
        expect(tile, [
          TempoTokens.colors.surface2,
          TempoTokens.colors.surface1,
        ]);
      });

      testWidgets('no url: the neutral tile', (tester) async {
        setPhone(tester);
        await tester.pumpWidget(
          _app(
            TempoCover(url: null, size: 100, accent: accent),
            TestCovers.resolve,
          ),
        );
        expect(_isOrange(_tile(tester)), isFalse);
      });

      testWidgets('loaded: the image replaces the tile', (tester) async {
        setPhone(tester);
        await tester.pumpWidget(
          _app(
            TempoCover(url: 'http://x/a', size: 100, accent: accent),
            TestCovers.resolve,
          ),
        );
        await TestCovers.settle(tester);
        await tester.pump(TempoTokens.motion.coverFade);
        await tester.pump();
        expect(find.byKey(const Key('cover-placeholder')), findsNothing);
        expect(find.byType(Image), findsOneWidget);
      });
    });
  }

  group('the proven path: a cover with a real accent', () {
    const accent = Color(0xFF3FD6D3);

    testWidgets('loading: the tile is still tinted with its own accent', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const TempoCover(url: 'http://x/a', size: 100, accent: '#3FD6D3'),
          (_) => const _NeverImage(),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      expect(_tile(tester), [
        _over(accent, TempoTokens.wash.coverTileTop),
        _over(accent, TempoTokens.wash.coverTileBottom),
      ]);
    });

    testWidgets('failed: the tile keeps its accent', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const TempoCover(url: 'http://x/a', size: 100, accent: '#3FD6D3'),
          (_) => const _FailingImage(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(_tile(tester).first, _over(accent, TempoTokens.wash.coverTileTop));
    });
  });

  group('every place that shows a cover uses the same neutral stand-in', () {
    testWidgets('a track row without an accent (Library, Search, Queue)', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const TrackRow(title: 'Song', coverUrl: 'http://x/a'),
          (_) => const _NeverImage(),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      expect(_isOrange(_tile(tester)), isFalse);
    });

    testWidgets('a playlist mosaic of covers without accents', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const TempoMosaic(
            urls: ['http://x/a', 'http://x/b', null, null],
            size: 120,
          ),
          (_) => const _NeverImage(),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      final tiles = find.byKey(const Key('cover-placeholder'));
      expect(tiles, findsNWidgets(4));
      for (var i = 0; i < 4; i++) {
        final box = tester.widget<DecoratedBox>(tiles.at(i));
        final g = (box.decoration as BoxDecoration).gradient! as LinearGradient;
        expect(_isOrange(g.colors), isFalse, reason: 'cell $i');
      }
    });

    testWidgets('an artist photo that is loading, with a cover fallback', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const ArtistPhoto(
            url: 'http://x/p',
            size: 80,
            fallback: TempoCover(url: 'http://x/c', circle: true, size: 80),
          ),
          (_) => const _NeverImage(),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      expect(_isOrange(_tile(tester)), isFalse);
    });
  });
}
