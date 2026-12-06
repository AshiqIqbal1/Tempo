import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/main.dart';
import 'package:tempo/src/views/album_detail.dart';
import 'package:tempo/src/views/artist_detail.dart';
import 'package:tempo/src/views/library.dart';
import 'package:tempo/src/views/playlists.dart';
import 'package:tempo/src/views/songs.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/state_view.dart';
import 'package:tempo/src/widgets/track_row.dart';

import '../support/library_server.dart';
import '../support/screen_harness.dart';

/// The Library layout the owner built ("Where you left off"): greeting and
/// title, the Continue listening hero, Recently added covers with See all,
/// Artists with All, a Browse shelf (Artists, Albums, Songs, Playlists) and
/// the Recommendations grid, above the mini player and nav bar. The order, the
/// shelf and the picks have their own tests in library_page_test.dart.
///
/// Each group is one criterion or edge case from the Library brief.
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
    WidgetTester tester,
    LibraryServer server, {
    FakeHandler? handler,
    double width = 360,
    double height = 800,
    double textScale = 1,
    Widget home = const Library(),
  }) async {
    setPhone(tester, width: width, height: height, textScale: textScale);
    await tester.pumpWidget(host(home, handler: handler));
    await settleScreen(tester);
  }

  Future<void> scrollTo(WidgetTester tester, Finder target) =>
      tester.scrollUntilVisible(
        target,
        300,
        scrollable: find.byType(Scrollable).first,
      );

  /// The album cards in Recently added, by their keys.
  Finder recentAlbums() => find.byWidgetPredicate(
    (w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('recent-album-'),
  );

  Finder artistCircles() => find.byWidgetPredicate(
    (w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('artist-circle-'),
  );

  /// Drags a horizontal row (0 is Recently added, 1 is Artists) to its far
  /// end. Rows build only what is on screen, so this is what shows whether
  /// anything past the first page exists.
  Future<void> scrollRowToEnd(WidgetTester tester, int row) async {
    final rows = find.byWidgetPredicate(
      (w) => w is ListView && w.scrollDirection == Axis.horizontal,
    );
    for (var i = 0; i < 60; i++) {
      await tester.drag(rows.at(row), const Offset(-500, 0));
      await tester.pump();
    }
  }

  void testWithServer(
    String name,
    Future<void> Function(WidgetTester tester, LibraryServer server) body, {
    required LibraryServer server,
  }) {
    clientTestWidgets(
      name,
      (tester) => body(tester, server),
      respond: server.call,
    );
  }

  group('order from top to bottom', () {
    testWithServer(
      'greeting, title, hero, Recently added, Artists, Browse, Recommendations',
      (tester, server) async {
        server
          ..albums = libraryAlbums(8)
          ..artists = libraryArtists(6);
        await open(tester, server, height: 2000);

        double top(Finder f) => tester.getTopLeft(f).dy;
        final greeting = top(find.textContaining('Good '));
        final title = top(find.text('Library'));
        final hero = top(find.byKey(const Key('library-hero')));
        final recent = top(find.text('Recently added'));
        final artists = top(find.text('Artists').first);
        final browse = top(find.byKey(const Key('browse-albums')));
        final picks = top(find.text('Recommendations'));

        expect(greeting, lessThan(title));
        expect(title, lessThan(hero));
        expect(hero, lessThan(recent));
        expect(recent, lessThan(artists));
        expect(artists, lessThan(browse));
        expect(browse, lessThan(picks));
        expect(tester.takeException(), isNull);
      },
      server: LibraryServer(),
    );

    testWithServer('the old layout is gone', (tester, server) async {
      server
        ..albums = libraryAlbums(4)
        ..artists = libraryArtists(3);
      await open(tester, server, height: 1400);
      expect(find.text("Today's mixes"), findsNothing);
      expect(find.text('Daily Mix'), findsNothing);
      expect(find.text('Discovery'), findsNothing);
      expect(
        find.text('All songs'),
        findsOneWidget,
        reason: 'only the line on the Songs card, not the old row',
      );
      expect(find.byType(TrackRow), findsNothing);
      expect(find.text('Shuffle'), findsNothing, reason: 'it moved to Songs');
      // Albums is a card on the Browse shelf. Artists is both the row's
      // section title and a card on the shelf.
      expect(find.text('Albums'), findsOneWidget);
      expect(find.text('Artists'), findsNWidgets(2));
    }, server: LibraryServer());
  });

  group('Browse shelf', () {
    testWithServer('shows Artists, Albums, Songs and Playlists', (
      tester,
      server,
    ) async {
      server
        ..albums = libraryAlbums(4)
        ..playlists = [
          {'id': 1, 'name': 'Road Trip', 'track_count': 2},
        ];
      await open(tester, server);
      expect(find.byKey(const Key('browse-artists')), findsOneWidget);
      expect(find.byKey(const Key('browse-albums')), findsOneWidget);
      expect(find.byKey(const Key('browse-songs')), findsOneWidget);
      expect(find.byKey(const Key('browse-playlists')), findsOneWidget);
    }, server: LibraryServer());

    testWithServer('shows counts where they are cheap', (tester, server) async {
      server
        ..albums = libraryAlbums(4)
        ..playlists = [
          {'id': 1, 'name': 'Road Trip', 'track_count': 2},
          {'id': 2, 'name': 'Late', 'track_count': 3},
        ];
      await open(tester, server);
      expect(
        find.descendant(
          of: find.byKey(const Key('browse-albums')),
          matching: find.text('4 albums'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('browse-playlists')),
          matching: find.text('2 playlists'),
        ),
        findsOneWidget,
      );
      // A song count would need the whole library; the card says All songs.
      expect(
        find.descendant(
          of: find.byKey(const Key('browse-songs')),
          matching: find.byType(Text),
        ),
        findsNWidgets(2),
        reason: 'the name and All songs',
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('browse-songs')),
          matching: find.text('All songs'),
        ),
        findsOneWidget,
      );
    }, server: LibraryServer());

    testWithServer('counts smart playlists with the others', (
      tester,
      server,
    ) async {
      server
        ..albums = libraryAlbums(4)
        ..playlists = [
          {'id': 1, 'name': 'Road Trip', 'track_count': 2},
        ]
        ..smartPlaylists = [
          {
            'id': -1,
            'name': 'Recently added',
            'track_count': 9,
            'smart': true,
            'builtin': true,
          },
          {'id': 7, 'name': 'Gym', 'track_count': 5, 'smart': true},
        ];
      await open(tester, server);
      expect(
        find.descendant(
          of: find.byKey(const Key('browse-playlists')),
          matching: find.text('3 playlists'),
        ),
        findsOneWidget,
        reason: 'one plain and two smart, as the Playlists screen lists them',
      );
    }, server: LibraryServer());

    testWithServer('Albums opens the full album list', (tester, server) async {
      server.albums = libraryAlbums(4);
      await open(tester, server);
      await scrollTo(tester, find.byKey(const Key('browse-albums')));
      await tester.tap(find.byKey(const Key('browse-albums')));
      await settleScreen(tester);
      expect(find.byType(AlbumBrowser), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlbumBrowser),
          matching: find.text('4 albums'),
        ),
        findsOneWidget,
      );
    }, server: LibraryServer());

    testWithServer('Songs opens the full song list with Shuffle', (
      tester,
      server,
    ) async {
      await open(tester, server);
      await scrollTo(tester, find.byKey(const Key('browse-songs')));
      await tester.tap(find.byKey(const Key('browse-songs')));
      await settleScreen(tester);
      expect(find.byType(SongsBrowser), findsOneWidget);
      expect(find.widgetWithText(PillButton, 'Shuffle'), findsOneWidget);
    }, server: LibraryServer());

    testWithServer('Playlists opens the playlist list', (tester, server) async {
      await open(tester, server);
      await scrollTo(tester, find.byKey(const Key('browse-playlists')));
      await tester.tap(find.byKey(const Key('browse-playlists')));
      await settleScreen(tester);
      expect(find.byType(PlaylistsView), findsOneWidget);
    }, server: LibraryServer());
  });

  group('Recently added', () {
    testWithServer('See all opens the full album list', (tester, server) async {
      server.albums = libraryAlbums(4);
      await open(tester, server);
      await scrollTo(tester, find.text('See all'));
      await tester.tap(find.text('See all'));
      await settleScreen(tester);
      expect(find.byType(AlbumBrowser), findsOneWidget);
    }, server: LibraryServer());

    testWithServer('loads and shows only the first 20 albums of 45', (
      tester,
      server,
    ) async {
      server.albums = libraryAlbums(45);
      await open(tester, server);
      expect(find.byKey(const Key('recent-album-1')), findsOneWidget);
      await scrollRowToEnd(tester, 0);
      expect(find.byKey(const Key('recent-album-20')), findsOneWidget);
      expect(find.byKey(const Key('recent-album-21')), findsNothing);
      expect(find.byKey(const Key('recent-album-45')), findsNothing);
    }, server: LibraryServer());

    testWithServer('a library of one album shows one card', (
      tester,
      server,
    ) async {
      server.albums = libraryAlbums(1);
      await open(tester, server);
      expect(recentAlbums(), findsOneWidget);
      expect(find.text('Album 0001'), findsOneWidget);
    }, server: LibraryServer());

    testWithServer('no albums hides the row', (tester, server) async {
      server.albums = [];
      await open(tester, server);
      expect(find.text('Recently added'), findsNothing);
      expect(find.text('See all'), findsNothing);
      expect(tester.takeException(), isNull);
    }, server: LibraryServer());

    testWithServer(
      'an album without cover art keeps an accent placeholder',
      (tester, server) async {
        server.albums = [
          {
            'album': 'No Art Yet',
            'artist': 'Quiet Band',
            'track_count': 3,
            'year': 2020,
            'first_track_id': null,
          },
        ];
        await open(tester, server);
        final cover = tester.widget<TempoCover>(
          find
              .descendant(
                of: find
                    .ancestor(
                      of: find.text('No Art Yet'),
                      matching: find.byType(Column),
                    )
                    .first,
                matching: find.byType(TempoCover),
              )
              .first,
        );
        expect(cover.url, isNull);
        expect(cover.accent, isNull, reason: 'the fallback accent');
        expect(tester.takeException(), isNull);
      },
      server: LibraryServer(),
    );

    testWithServer('a very long title is one line with an ellipsis', (
      tester,
      server,
    ) async {
      server.albums = [
        {
          'album': Edge.longTitle,
          'artist': Edge.longArtist,
          'track_count': 9,
          'year': 2001,
          'first_track_id': 1,
        },
      ];
      await open(tester, server, width: 320);
      final title = tester.widget<Text>(find.text(Edge.longTitle));
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
      expect(tester.takeException(), isNull);
    }, server: LibraryServer());

    testWithServer('tapping a card opens that album', (tester, server) async {
      server.albums = libraryAlbums(3);
      await open(tester, server);
      await tester.tap(find.byKey(const Key('recent-album-2')));
      await settleScreen(tester);
      expect(find.byType(AlbumDetailView), findsOneWidget);
    }, server: LibraryServer());

    testWithServer(
      'while the albums load, the row shows placeholders, not an error',
      (tester, server) async {
        server
          ..albums = libraryAlbums(3)
          ..albumsGate = Completer<void>();
        await open(tester, server);
        expect(find.byKey(const Key('recent-loading')), findsOneWidget);
        expect(find.text('Could not load albums'), findsNothing);
        server.albumsGate!.complete();
        await settleScreen(tester);
        expect(find.byKey(const Key('recent-loading')), findsNothing);
        expect(recentAlbums(), findsNWidgets(3));
      },
      server: LibraryServer(),
    );

    testWithServer(
      'an error in the row shows Retry there, and the rest still shows',
      (tester, server) async {
        server
          ..albums = libraryAlbums(3)
          ..artists = libraryArtists(2)
          ..failingPaths.add('/albums');
        await open(tester, server);
        expect(find.text('Could not load albums'), findsOneWidget);
        expect(find.byKey(const Key('browse-albums')), findsOneWidget);
        expect(find.text('Artists'), findsNWidgets(2));
        expect(tester.takeException(), isNull);

        server.failingPaths.clear();
        await tester.tap(find.widgetWithText(TextButton, 'Retry'));
        await settleScreen(tester);
        expect(find.text('Could not load albums'), findsNothing);
        expect(recentAlbums(), findsNWidgets(3));
      },
      server: LibraryServer(),
    );
  });

  group('Artists', () {
    testWithServer('shows the first 20 of 30 artists, in round images', (
      tester,
      server,
    ) async {
      server
        ..albums = libraryAlbums(2)
        ..artists = libraryArtists(30);
      await open(tester, server, height: 1400);
      final circle = tester.widget<TempoCover>(
        find.descendant(
          of: find.byKey(const Key('artist-circle-Artist 1')),
          matching: find.byType(TempoCover),
        ),
      );
      expect(circle.circle, isTrue, reason: 'a round image');
      await scrollRowToEnd(tester, 1);
      expect(find.byKey(const Key('artist-circle-Artist 20')), findsOneWidget);
      expect(find.byKey(const Key('artist-circle-Artist 21')), findsNothing);
    }, server: LibraryServer());

    testWithServer('All opens the full artist list', (tester, server) async {
      server.artists = libraryArtists(3);
      await open(tester, server);
      await scrollTo(tester, find.text('All'));
      await tester.tap(find.text('All'));
      await settleScreen(tester);
      expect(find.byType(ArtistBrowser), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ArtistBrowser),
          matching: find.text('3 artists'),
        ),
        findsOneWidget,
      );
    }, server: LibraryServer());

    testWithServer('tapping an artist opens that artist', (
      tester,
      server,
    ) async {
      server.artists = libraryArtists(3);
      await open(tester, server);
      await scrollTo(tester, find.byKey(const Key('artist-circle-Artist 2')));
      await tester.tap(find.byKey(const Key('artist-circle-Artist 2')));
      await settleScreen(tester);
      expect(find.byType(ArtistDetailView), findsOneWidget);
    }, server: LibraryServer());

    testWithServer('no artists hides the row', (tester, server) async {
      await open(tester, server);
      expect(artistCircles(), findsNothing);
      expect(find.text('All'), findsNothing);
    }, server: LibraryServer());
  });

  group('first run and history', () {
    testWithServer('with no history the hero starts a shuffled mix', (
      tester,
      server,
    ) async {
      await open(tester, server);
      expect(find.text('START LISTENING'), findsOneWidget);
      expect(find.text('Shuffle your library'), findsOneWidget);
      expect(find.text('A mix of 50 tracks'), findsOneWidget);
    }, server: LibraryServer());
  });

  group('states and layout', () {
    testWithServer('pull to refresh reloads the rows', (tester, server) async {
      server.albums = libraryAlbums(2);
      await open(tester, server);
      final before = server.to('/albums').length;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
      await tester.pump();
      await settleScreen(tester);
      expect(server.to('/albums').length, greaterThan(before));
    }, server: LibraryServer());

    testWithServer('a 1,200 album, 47 artist library scrolls cleanly', (
      tester,
      server,
    ) async {
      server
        ..albums = libraryAlbums(1200)
        ..artists = libraryArtists(47);
      await open(tester, server, height: 1400);
      await scrollRowToEnd(tester, 0);
      await scrollRowToEnd(tester, 1);
      expect(find.byKey(const Key('recent-album-20')), findsOneWidget);
      expect(find.byKey(const Key('recent-album-21')), findsNothing);
      expect(find.byKey(const Key('artist-circle-Artist 20')), findsOneWidget);
      expect(find.byKey(const Key('artist-circle-Artist 21')), findsNothing);
      for (var i = 0; i < 8; i++) {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
        await tester.pump();
        expect(tester.takeException(), isNull);
      }
    }, server: LibraryServer());

    for (final size in const [(320.0, 568.0), (360.0, 640.0), (640.0, 360.0)]) {
      testWithServer(
        'a ${size.$1.toInt()} x ${size.$2.toInt()} screen does not overflow',
        (tester, server) async {
          server
            ..albums = libraryAlbums(6)
            ..artists = libraryArtists(6);
          await open(tester, server, width: size.$1, height: size.$2);
          expect(tester.takeException(), isNull);
          await tester.drag(
            find.byType(CustomScrollView),
            const Offset(0, -300),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        },
        server: LibraryServer(),
      );
    }

    testWithServer('nothing sits under the mini player', (
      tester,
      server,
    ) async {
      server
        ..albums = libraryAlbums(8)
        ..artists = libraryArtists(8);
      final handler = FakeHandler()..nowPlaying(track(7, title: 'Playing'));
      // The app shell, which holds the mini player and nav bar.
      await open(tester, server, handler: handler, home: const HomeScreen());
      handler.markPlaying(true);
      await tester.pump();
      await tester.pump();
      final mini = find.byKey(const Key('mini-card'));
      expect(mini, findsOneWidget);
      final scrollBottom = tester
          .getBottomLeft(find.byType(CustomScrollView))
          .dy;
      expect(
        scrollBottom,
        lessThanOrEqualTo(tester.getTopLeft(mini).dy),
        reason: 'the list ends above the mini player',
      );
    }, server: LibraryServer());

    testWithServer(
      'a landscape phone reflows without overflow and still reaches Browse '
      'and Recommendations',
      (tester, server) async {
        server
          ..albums = libraryAlbums(8)
          ..artists = libraryArtists(8);
        await open(tester, server, width: 740, height: 360);
        expect(tester.takeException(), isNull);
        expect(find.text('Library'), findsOneWidget);
        await scrollTo(tester, find.byKey(const Key('browse-albums')));
        expect(find.byKey(const Key('browse-albums')), findsOneWidget);
        await scrollTo(tester, find.text('Recommendations'));
        expect(find.text('Recommendations'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      server: LibraryServer(),
    );

    testWithServer('the empty library still shows the empty state', (
      tester,
      server,
    ) async {
      server.tracks = [];
      await open(tester, server);
      expect(find.byType(TempoStateView), findsOneWidget);
      expect(find.text('Your library is empty'), findsOneWidget);
    }, server: LibraryServer());
  });

  group('the Songs list', () {
    testWithServer(
      'pages through the old /tracks route, 100 at a time',
      (tester, server) async {
        server.tracks = manyTracks(250);
        await open(tester, server);
        await scrollTo(tester, find.byKey(const Key('browse-songs')));
        await tester.tap(find.byKey(const Key('browse-songs')));
        await settleScreen(tester);
        final pages = server.to('/tracks');
        expect(pages, isNotEmpty);
        expect(pages.first.queryParameters['limit'], '100');
        expect(pages.first.queryParameters['offset'], '0');
      },
      server: LibraryServer(),
    );
  });
}
