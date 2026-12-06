import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/views/library.dart';
import 'package:tempo/src/widgets/cover.dart';

import '../support/cover_probe.dart';
import '../support/library_server.dart';
import '../support/screen_harness.dart';

/// What the Library asks the server for, against what it shows. The covers
/// there are shown from 52 dp (a row) to the width of the screen (the hero),
/// and each must be asked for at the pixels it is drawn at on this phone, no
/// fewer (a stretched thumbnail) and no more than the next step up (bytes on
/// mobile data).
///
/// Set TEMPO_COVER_LOG to a file to also write what a cold start asked for
/// (one entry per distinct cover url), for counting bytes.
void main() {
  late Uint8List png, tiny;

  setUpAll(() async {
    await loadBundledFonts();
    png = await squarePng(1024);
    tiny = await squarePng(120);
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  void libraryTest(
    String name,
    Future<void> Function(WidgetTester tester, LibraryServer server) body,
  ) {
    final server = LibraryServer(
      tracks: manyTracks(40),
      albums: libraryAlbums(24),
      artists: libraryArtists(12),
    );
    clientTestWidgets(
      name,
      (tester) => body(tester, server),
      respond: server.call,
    );
  }

  /// Opens the Library on a Galaxy A15 sized screen (1080 x 2340 px at
  /// 450 dpi, so 384 x 832 dp at 2.8125 x) unless told otherwise.
  Future<CoverProbe> open(
    WidgetTester tester, {
    FakeHandler? handler,
    double dpr = 2.8125,
    Uint8List? art,
  }) async {
    final probe = CoverProbe(art ?? png);
    setPhone(tester, width: 1080 / dpr, height: 2340 / dpr, dpr: dpr);
    await tester.pumpWidget(
      host(
        CoverImages(resolver: probe.resolve, child: const Library()),
        handler: handler,
      ),
    );
    await settleScreen(tester);
    return probe;
  }

  /// A handler showing [track] as the app does: the item the real handler
  /// builds, with the thumbnail address as its artUri.
  FakeHandler playing(int id) {
    final t = track(id, accent: '#3FD6D3');
    final handler = FakeHandler()..nowPlaying(t);
    handler.mediaItem.add(mediaItemFor(t, testMedia));
    return handler;
  }

  /// Each cover on screen: its url and the pixels it needs on a screen of
  /// [dpr] (its longer side, since a cover fills its slot).
  List<({String url, double need, Size size})> covers(
    WidgetTester tester,
    double dpr,
  ) {
    final out = <({String url, double need, Size size})>[];
    for (final element in find.byType(Image).evaluate()) {
      final image = (element.widget as Image).image;
      if (image is! ResizeImage) continue;
      final provider = image.imageProvider;
      if (provider is! UrlImage) continue;
      final size = tester.getSize(find.byElementPredicate((e) => e == element));
      out.add((
        url: provider.url,
        need: (size.width > size.height ? size.width : size.height) * dpr,
        size: size,
      ));
    }
    return out;
  }

  group('the hero', () {
    libraryTest('asks for a cover sharp at its width, not the thumbnail', (
      tester,
      server,
    ) async {
      final probe = await open(tester, handler: playing(3));
      final hero = find.byKey(const Key('library-hero'));
      final urls = [
        for (final e
            in find
                .descendant(of: hero, matching: find.byType(Image))
                .evaluate())
          if (((e.widget as Image).image as ResizeImage).imageProvider
              case final UrlImage u)
            u.url,
      ];
      expect(urls, hasLength(1));
      final width = tester.getSize(hero).width;
      // 352 dp at 2.8125 x is 990 px: the 1024 step. The thumbnail it drew
      // before is 256 px, stretched nearly four times.
      expect(width * 2.8125, closeTo(990, 1));
      expect(widthOfCoverUrl(urls.single), 1024);
      expect(widthOfCoverUrl(urls.single), stepFor(width * 2.8125));
      expect(probe.asked, contains(urls.single));
    });

    libraryTest('follows the pixel ratio of the screen', (
      tester,
      server,
    ) async {
      for (final dpr in [2.0, 3.5]) {
        imageCache.clear();
        final probe = await open(tester, handler: playing(3), dpr: dpr);
        final hero = find.byKey(const Key('library-hero'));
        final width = tester.getSize(hero).width;
        final url = probe.asked.firstWhere(
          (u) => u.contains('/tracks/3/art'),
          orElse: () => fail('the hero did not ask for track 3 at $dpr x'),
        );
        expect(widthOfCoverUrl(url), stepFor(width * dpr), reason: '$dpr x');
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  group('the hero with art that is too small for it', () {
    libraryTest('sits on the accent tile at the end, away from the text', (
      tester,
      server,
    ) async {
      // 120 px of art for a 990 px card: more than twice too small.
      await open(tester, handler: playing(3), art: tiny);
      final hero = find.byKey(const Key('library-hero'));
      final matte = find.descendant(
        of: hero,
        matching: find.byKey(const Key('cover-matte')),
      );
      expect(matte, findsOneWidget);
      final card = tester.getRect(hero);
      final art = tester.getRect(
        find.descendant(of: hero, matching: find.byType(RawImage)).first,
      );
      expect(
        card.contains(art.topLeft) && card.contains(art.bottomRight),
        isTrue,
      );
      // 120 px at 1.5x is 180 px, 64 dp.
      expect(art.width, closeTo(120 * 1.5 / 2.8125, 0.5));
      expect(art.center.dx, greaterThan(card.center.dx));
      expect(art.center.dy, closeTo(card.center.dy, 0.5));
      expect(tester.takeException(), isNull);
    });

    libraryTest('art that fills the card is not matted', (
      tester,
      server,
    ) async {
      await open(tester, handler: playing(3));
      expect(find.byKey(const Key('cover-matte')), findsNothing);
    });
  });

  group('every cover on the Library', () {
    for (final dpr in [2.0, 2.8125, 3.0, 3.5]) {
      libraryTest(
        'is asked for at the pixels it is shown at on a $dpr x screen',
        (tester, server) async {
          await open(tester, handler: playing(3), dpr: dpr);
          final shown = covers(tester, dpr);
          // The hero and the first cards are on screen, and rows below them.
          expect(shown.length, greaterThanOrEqualTo(4));
          for (final c in shown) {
            if (widthOfCoverUrl(c.url) == null) continue;
            expect(
              widthOfCoverUrl(c.url),
              stepFor(c.need.ceil()),
              reason:
                  '${c.url} is shown ${c.size.width.round()} x '
                  '${c.size.height.round()} dp = ${c.need.round()} px',
            );
          }
        },
      );
    }

    libraryTest('the largest cover is the hero, then the album cards', (
      tester,
      server,
    ) async {
      await open(tester, handler: playing(3));
      final steps =
          covers(tester, 2.8125)
              .map((c) => widthOfCoverUrl(c.url))
              .whereType<int>()
              .toSet()
              .toList()
            ..sort();
      // Rows and collage cells ask for the thumbnail, the 150 dp album cards
      // for 512, the hero for 1024: three sizes, none of them guessed.
      expect(steps, containsAllInOrder([256, 512, 1024]));
      expect(steps.last, 1024);
    });

    libraryTest('writes what a cold start asks for, for counting bytes', (
      tester,
      server,
    ) async {
      final out = Platform.environment['TEMPO_COVER_LOG'];
      final probe = await open(tester, handler: playing(3));
      final shown = covers(tester, 2.8125);
      final distinct = {for (final c in shown) c.url: c.need}.entries.toList();
      expect(distinct, isNotEmpty);
      if (out != null) {
        File(out).writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert({
            'dpr': 2.8125,
            'asked': probe.asked.toSet().toList(),
            'shown': [
              for (final e in distinct)
                {
                  'url': e.key,
                  'needPx': e.value.round(),
                  'step': widthOfCoverUrl(e.key),
                },
            ],
          }),
        );
      }
    });
  });
}
