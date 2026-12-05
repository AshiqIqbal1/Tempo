import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/album_detail.dart';
import 'package:tempo/src/views/artist_detail.dart';
import 'package:tempo/src/views/library.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/cover_cache.dart';
import 'package:tempo/src/widgets/state_view.dart';

import '../support/library_server.dart';
import '../support/screen_harness.dart';

/// The Library screen (S01-B with the Browse row), and the Artists and Albums
/// pages it opens from All and See all.
///
/// The server stub records every request so a test can check what the
/// screen asks for. The layout and edge cases are in library_layout_test.dart.
void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  Future<void> open(
    WidgetTester tester, {
    FakeHandler? handler,
    double textScale = 1.0,
    Widget home = const Library(),
  }) async {
    setPhone(tester, textScale: textScale);
    await tester.pumpWidget(host(home, handler: handler));
    await settleScreen(tester);
  }

  Future<void> scrollTo(WidgetTester tester, Finder target) =>
      tester.scrollUntilVisible(
        target,
        300,
        scrollable: find.byType(Scrollable).first,
      );

  void screenTest(
    String name,
    Future<void> Function(WidgetTester tester, LibraryServer server) body, {
    LibraryServer? server,
  }) {
    final s = server ?? LibraryServer(albums: libraryAlbums(4));
    clientTestWidgets(name, (tester) => body(tester, s), respond: s.call);
  }

  group('greeting', () {
    test('follows the time of day', () {
      expect(greetingFor(DateTime(2026, 1, 1, 6)), 'Good morning');
      expect(greetingFor(DateTime(2026, 1, 1, 11, 59)), 'Good morning');
      expect(greetingFor(DateTime(2026, 1, 1, 12)), 'Good afternoon');
      expect(greetingFor(DateTime(2026, 1, 1, 17, 59)), 'Good afternoon');
      expect(greetingFor(DateTime(2026, 1, 1, 18)), 'Good evening');
      expect(greetingFor(DateTime(2026, 1, 1, 23)), 'Good evening');
      expect(greetingFor(DateTime(2026, 1, 1, 2)), 'Good evening');
    });
  });

  group('S01 Library', () {
    screenTest('greeting, title and the idle hero', (tester, server) async {
      await open(tester);
      expect(find.textContaining('Good '), findsOneWidget);
      expect(find.text('Library'), findsOneWidget);
      expect(find.text('START LISTENING'), findsOneWidget);
      expect(find.text('Shuffle your library'), findsOneWidget);
      expect(find.text('A mix of 50 tracks'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    screenTest(
      'loads 150 random tracks to decide whether the library is empty',
      (tester, server) async {
        await open(tester);
        expect(server.requests.first.path, '/tracks/shuffle');
        expect(server.requests.first.queryParameters['limit'], '150');
      },
    );

    screenTest('the title is Space Grotesk 40', (tester, server) async {
      await open(tester);
      final title = tester.widget<Text>(find.text('Library'));
      expect(title.style!.fontSize, 40);
      expect(title.style!.fontFamily, 'Space Grotesk');
    });

    screenTest('the idle hero starts a 50 track mix', (tester, server) async {
      final handler = FakeHandler();
      await open(tester, handler: handler);
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('library-hero')),
          matching: find.byType(PlayFab),
        ),
      );
      await settleScreen(tester);
      expect(server.shuffleLimits.where((l) => l == '50'), isNotEmpty);
      expect(handler.loaded, hasLength(1));
    });

    screenTest('the hero shows what is playing and pauses it', (
      tester,
      server,
    ) async {
      final handler = FakeHandler()
        ..nowPlaying(track(7, title: 'Midnight Embers', artist: 'Kaito Mori'));
      await open(tester, handler: handler);
      handler.markPlaying(true);
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);
      final hero = find.byKey(const Key('library-hero'));
      expect(
        find.descendant(of: hero, matching: find.text('CONTINUE LISTENING')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: hero, matching: find.text('Midnight Embers')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: hero, matching: find.textContaining('Kaito Mori')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: hero, matching: find.byIcon(Icons.pause_rounded)),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(of: hero, matching: find.byType(PlayFab)),
      );
      expect(handler.pauses, 1);
      expect(handler.loaded, isEmpty);
    });

    screenTest('a paused hero resumes the last track', (tester, server) async {
      final handler = FakeHandler()..nowPlaying(track(7));
      await open(tester, handler: handler);
      handler.markPlaying(false);
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('library-hero')),
          matching: find.byType(PlayFab),
        ),
      );
      expect(handler.plays, 1);
    });

    screenTest('the hero cover decodes at its displayed width', (
      tester,
      server,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(1, accent: '#3FD6D3'));
      await open(tester, handler: handler);
      final hero = find.byKey(const Key('library-hero'));
      final image =
          tester
                  .widget<Image>(
                    find
                        .descendant(of: hero, matching: find.byType(Image))
                        .first,
                  )
                  .image
              as ResizeImage;
      final width = tester.getSize(hero).width;
      expect(image.width, coverDecodeWidth(width, 2));
    });

    screenTest('the header sits on an accent wash, not a blurred cover', (
      tester,
      server,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(1, accent: '#3FD6D3'));
      await open(tester, handler: handler);
      final washes = tester
          .widgetList<DecoratedBox>(find.byType(DecoratedBox))
          .map((d) => d.decoration)
          .whereType<BoxDecoration>()
          .map((d) => d.gradient)
          .whereType<LinearGradient>()
          .where((g) => g.colors.first.toARGB32() & 0xFFFFFF == 0x3FD6D3);
      expect(washes, isNotEmpty);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
    });

    screenTest('shows progress while the library loads', (
      tester,
      server,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(host(const Library()));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await settleScreen(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    screenTest(
      'an empty library says so and offers a refresh',
      (tester, server) async {
        await open(tester);
        expect(find.byType(TempoStateView), findsOneWidget);
        expect(find.text('Your library is empty'), findsOneWidget);
        expect(find.text('Refresh'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      server: LibraryServer(tracks: []),
    );

    screenTest('an unreachable server shows the error and Retry works', (
      tester,
      server,
    ) async {
      server.fail = true;
      await open(tester);
      expect(find.text('Could not load library'), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
      server.fail = false;
      await tester.tap(find.text('Retry'));
      await settleScreen(tester);
      expect(find.text('Could not load library'), findsNothing);
      expect(find.text('Library'), findsOneWidget);
    });

    for (final scale in [1.0, 1.3]) {
      screenTest(
        'long and international text at ${scale}x: nothing overflows',
        (tester, server) async {
          final texts = [
            Edge.longTitle,
            Edge.arabic,
            Edge.hebrew,
            Edge.japanese,
            Edge.emoji,
            Edge.mixed,
          ];
          server.albums = [
            for (var i = 0; i < texts.length; i++)
              {
                'album': texts[i],
                'artist': Edge.longArtist,
                'track_count': 8,
                'year': 2000,
                'first_track_id': i + 1,
              },
          ];
          final handler = FakeHandler()
            ..nowPlaying(
              track(1, title: Edge.longTitle, artist: Edge.longArtist),
            );
          await open(tester, handler: handler, textScale: scale);
          expect(tester.takeException(), isNull);
          for (var i = 0; i < 6; i++) {
            await tester.drag(
              find.byType(CustomScrollView),
              const Offset(0, -400),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);
          }
        },
        server: LibraryServer(albums: const []),
      );
    }

    for (final state in ['loaded', 'empty', 'error']) {
      screenTest(
        '$state at 360 dp, 1.3x does not overflow',
        (tester, server) async {
          await open(tester, textScale: 1.3);
          expect(tester.takeException(), isNull);
        },
        server: LibraryServer(
          tracks: state == 'empty' ? [] : null,
          albums: libraryAlbums(4),
        )..fail = state == 'error',
      );
    }
  });

  group('Artists page, opened from All', () {
    Future<void> openArtists(
      WidgetTester tester,
      LibraryServer server, {
      double scale = 1,
    }) async {
      await open(tester, textScale: scale);
      await scrollTo(tester, find.text('All'));
      await tester.tap(find.text('All'));
      await settleScreen(tester);
      await tester.pump(const Duration(milliseconds: 500));
    }

    screenTest('lists each artist with its track count', (
      tester,
      server,
    ) async {
      server.artists = libraryArtists(3);
      await openArtists(tester, server);
      expect(find.text('3 artists'), findsOneWidget);
      expect(find.text('Artist 1'), findsOneWidget);
      expect(find.text('5 tracks'), findsOneWidget);
      expect(server.requests.map((u) => u.path), contains('/artists'));
    });

    screenTest('rows are 68 dp with an avatar, name, count and chevron', (
      tester,
      server,
    ) async {
      server.artists = libraryArtists(3);
      await openArtists(tester, server);
      final row = find.byKey(const Key('artist-row-Artist 1'));
      expect(tester.getSize(row).height, greaterThanOrEqualTo(68));
      expect(
        find.descendant(
          of: row,
          matching: find.byIcon(Icons.chevron_right_rounded),
        ),
        findsOneWidget,
      );
    });

    screenTest('tapping an artist opens that artist page', (
      tester,
      server,
    ) async {
      server.artists = libraryArtists(2);
      await openArtists(tester, server);
      await tester.tap(find.text('Artist 2'));
      await settleScreen(tester);
      expect(find.byType(ArtistDetailView), findsOneWidget);
      final asked = server.to('/artists/tracks');
      expect(asked.single.queryParameters['name'], 'Artist 2');
    });

    screenTest('back returns to the library', (tester, server) async {
      server.artists = libraryArtists(1);
      await openArtists(tester, server);
      await tester.tap(find.byTooltip('Back'));
      // maybePop completes in a microtask: one frame starts the transition.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byTooltip('Back'), findsNothing);
      expect(find.byType(ArtistBrowser), findsNothing);
      // Back on the Library: the section title, and the Artists card on the
      // Browse shelf with its count.
      expect(find.text('Artists'), findsNWidgets(2));
      expect(find.text('1 artist'), findsOneWidget);
    });

    screenTest('no artists yet', (tester, server) async {
      // The Artists row is hidden with no artists, so the page is opened
      // directly.
      server.artists = [];
      setPhone(tester);
      await tester.pumpWidget(host(const ArtistBrowser()));
      await settleScreen(tester);
      expect(find.text('No artists yet'), findsOneWidget);
      expect(find.byType(TempoStateView), findsOneWidget);
    });

    screenTest('one artist is singular', (tester, server) async {
      server.artists = [
        {'artist': 'Solo', 'track_count': 1},
      ];
      await openArtists(tester, server);
      expect(find.text('1 artist'), findsOneWidget);
      expect(find.text('1 track'), findsOneWidget);
    });

    for (final scale in [1.0, 1.3]) {
      screenTest('long and international names do not overflow at ${scale}x', (
        tester,
        server,
      ) async {
        server.artists = [
          for (final (i, n) in [
            Edge.longArtist,
            Edge.arabic,
            Edge.hebrew,
            Edge.japanese,
            Edge.emoji,
          ].indexed)
            {'artist': n, 'track_count': i + 5},
        ];
        await openArtists(tester, server, scale: scale);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Albums page, opened from See all', () {
    Future<void> openAlbums(
      WidgetTester tester,
      LibraryServer server, {
      double scale = 1,
    }) async {
      await open(tester, textScale: scale);
      await scrollTo(tester, find.text('See all'));
      await tester.tap(find.text('See all'));
      await settleScreen(tester);
      await tester.pump(const Duration(milliseconds: 500));
    }

    screenTest('is a two column grid of 20 dp cornered covers', (
      tester,
      server,
    ) async {
      server.albums = libraryAlbums(4);
      await openAlbums(tester, server);
      final a = tester.getTopLeft(find.byKey(const Key('album-tile-1')));
      final b = tester.getTopLeft(find.byKey(const Key('album-tile-2')));
      final c = tester.getTopLeft(find.byKey(const Key('album-tile-3')));
      expect(a.dy, b.dy, reason: 'two per row');
      expect(c.dy, greaterThan(a.dy));
      final cover = tester.widget<TempoCover>(
        find.descendant(
          of: find.byKey(const Key('album-tile-1')),
          matching: find.byType(TempoCover),
        ),
      );
      expect(cover.radius, TempoTokens.radius.cardAll);
      expect(
        tester
            .widget<Image>(
              find
                  .descendant(
                    of: find.byKey(const Key('album-tile-1')),
                    matching: find.byType(Image),
                  )
                  .first,
            )
            .image,
        isA<ResizeImage>(),
      );
      expect(find.text('4 albums'), findsOneWidget);
    });

    screenTest('tapping an album opens that album, not its artist', (
      tester,
      server,
    ) async {
      server.albums = libraryAlbums(2);
      await openAlbums(tester, server);
      await tester.tap(find.text('Album 0002'));
      await settleScreen(tester);
      expect(find.byType(AlbumDetailView), findsOneWidget);
      expect(find.byType(ArtistDetailView), findsNothing);
    });

    screenTest('no albums yet', (tester, server) async {
      // The Recently added row is hidden with no albums, so the page is
      // opened directly.
      server.albums = [];
      setPhone(tester);
      await tester.pumpWidget(host(const AlbumBrowser()));
      await settleScreen(tester);
      expect(find.text('No albums yet'), findsOneWidget);
    });

    for (final scale in [1.0, 1.3]) {
      screenTest('long and international names do not overflow at ${scale}x', (
        tester,
        server,
      ) async {
        server.albums = [
          for (final (i, n) in [
            Edge.longTitle,
            Edge.arabic,
            Edge.hebrew,
            Edge.japanese,
            Edge.emoji,
            Edge.mixed,
          ].indexed)
            {
              'album': n,
              'artist': Edge.longArtist,
              'track_count': 8,
              'first_track_id': i + 1,
            },
        ];
        await openAlbums(tester, server, scale: scale);
        expect(tester.takeException(), isNull);
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
        await tester.pump();
        expect(tester.takeException(), isNull);
      });
    }
  });
}
