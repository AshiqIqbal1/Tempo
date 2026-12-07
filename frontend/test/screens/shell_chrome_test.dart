import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/main.dart';
import 'package:tempo/src/views/album_detail.dart';
import 'package:tempo/src/views/appearance.dart';
import 'package:tempo/src/views/artist_detail.dart';
import 'package:tempo/src/views/connect_server.dart';
import 'package:tempo/src/views/library.dart';
import 'package:tempo/src/views/playlist_detail.dart';
import 'package:tempo/src/views/playlists.dart';
import 'package:tempo/src/views/songs.dart';
import 'package:tempo/src/views/streaming_quality.dart';
import 'package:tempo/src/widgets/full_player.dart';
import 'package:tempo/src/widgets/nav_bar.dart';

import '../support/library_server.dart';
import '../support/screen_harness.dart';

/// What is playing stays visible and openable. The mini player and the tab
/// bar belong to the app shell, so every screen opened from a tab has to be
/// opened inside the shell, not over it. Each journey here opens one screen
/// the way a person would, from the Library, the Playlists tab or Settings.
void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  // A screen pushed over the shell leaves the shell built underneath, so
  // "in the tree" proves nothing. Only a widget a tap can reach is showing.
  final miniCard = find.byKey(const Key('mini-card')).hitTestable();
  final navBar = find.byType(TempoNavBar).hitTestable();

  /// The server for the whole app: a library, one playlist, and the track
  /// lists behind an album, an artist and the playlist.
  Future<http.Response> Function(http.Request) respond() {
    final server = LibraryServer()
      ..albums = libraryAlbums(8)
      ..artists = libraryArtists(6)
      ..playlists = [
        {'id': 1, 'name': 'Gym', 'track_count': 12},
      ];
    return (req) async {
      switch (req.url.path) {
        case '/albums/tracks':
        case '/playlists/1/tracks':
          return jsonResponse(manyTracks(3));
      }
      return server.call(req);
    };
  }

  Future<void> tapAt(WidgetTester tester, Finder target) async {
    if (target.evaluate().isEmpty) {
      // Rows below the fold are not built until they scroll near.
      await tester.scrollUntilVisible(
        target,
        300,
        scrollable: find.byType(Scrollable).hitTestable().first,
      );
    }
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await settleScreen(tester);
  }

  Future<void> openShell(WidgetTester tester, FakeHandler handler) async {
    SharedPreferences.setMockInitialValues({});
    setPhone(tester);
    await tester.pumpWidget(host(const HomeScreen(), handler: handler));
    await settleScreen(tester);
  }

  Future<void> goToTab(WidgetTester tester, IconData icon) async {
    await tester.tap(find.byIcon(icon));
    await settleScreen(tester);
  }

  /// A screen to open, and the widget that proves it is showing.
  final screens =
      <String, ({Future<void> Function(WidgetTester) go, Type is_})>{
        'Songs, from the Library': (
          go: (t) => tapAt(t, find.byKey(const Key('browse-songs'))),
          is_: SongsBrowser,
        ),
        'Albums, from the Library': (
          go: (t) => tapAt(t, find.byKey(const Key('browse-albums'))),
          is_: AlbumBrowser,
        ),
        'an album, from Recently added': (
          go: (t) => tapAt(t, find.byKey(const Key('recent-album-1'))),
          is_: AlbumDetailView,
        ),
        'an album, from the Albums list': (
          go: (t) async {
            await tapAt(t, find.byKey(const Key('browse-albums')));
            await tapAt(t, find.byKey(const Key('album-tile-1')));
          },
          is_: AlbumDetailView,
        ),
        'an artist, from the Library': (
          go: (t) => tapAt(t, find.byKey(const Key('artist-circle-Artist 1'))),
          is_: ArtistDetailView,
        ),
        'Artists, from All': (
          go: (t) => tapAt(t, find.text('All')),
          is_: ArtistBrowser,
        ),
        'an artist, from the Artists list': (
          go: (t) async {
            await tapAt(t, find.text('All'));
            await tapAt(t, find.byKey(const Key('artist-row-Artist 1')));
          },
          is_: ArtistDetailView,
        ),
        'Playlists, from the Library': (
          go: (t) => tapAt(t, find.byKey(const Key('browse-playlists'))),
          is_: PlaylistsView,
        ),
        'a playlist, from the Library': (
          go: (t) async {
            await tapAt(t, find.byKey(const Key('browse-playlists')));
            await tapAt(t, find.byKey(const Key('playlist-tile-1')));
          },
          is_: PlaylistDetailView,
        ),
        'a playlist, from the Playlists tab': (
          go: (t) async {
            await goToTab(t, Icons.queue_music_outlined);
            await tapAt(t, find.byKey(const Key('playlist-tile-1')));
          },
          is_: PlaylistDetailView,
        ),
        'Streaming quality, from Settings': (
          go: (t) async {
            await goToTab(t, Icons.settings_outlined);
            await tapAt(t, find.byKey(const Key('settings-row-streaming')));
          },
          is_: StreamingQualityPage,
        ),
        'Appearance, from Settings': (
          go: (t) async {
            await goToTab(t, Icons.settings_outlined);
            await tapAt(t, find.byKey(const Key('settings-row-appearance')));
          },
          is_: AppearancePage,
        ),
        'the server screen, from Settings': (
          go: (t) async {
            await goToTab(t, Icons.settings_outlined);
            await tapAt(t, find.byKey(const Key('settings-row-server')));
          },
          is_: ConnectServerView,
        ),
      };

  group('with a song loaded', () {
    for (final entry in screens.entries) {
      clientTestWidgets('${entry.key} keeps the mini player and the tab bar', (
        tester,
      ) async {
        final handler = FakeHandler()
          ..nowPlaying(track(7, title: 'Singappenney'));
        await openShell(tester, handler);
        handler.markPlaying(true);
        await tester.pump();
        await entry.value.go(tester);

        expect(
          find.byType(entry.value.is_),
          findsOneWidget,
          reason: 'the screen opened',
        );
        expect(miniCard, findsOneWidget, reason: 'the mini player shows');
        expect(navBar, findsOneWidget, reason: 'the tab bar shows');
        expect(find.text('Singappenney'), findsWidgets);
      }, respond: respond());
    }

    clientTestWidgets(
      'the mini player opens the full player from a pushed screen',
      (tester) async {
        final handler = FakeHandler()
          ..nowPlaying(track(7, title: 'Singappenney'));
        await openShell(tester, handler);
        handler.markPlaying(true);
        await tester.pump();
        await tapAt(tester, find.byKey(const Key('browse-songs')));

        await tester.tap(miniCard);
        await settleScreen(tester);

        expect(find.byType(FullPlayer), findsOneWidget);
      },
      respond: respond(),
    );

    clientTestWidgets('the Library tab itself still has both', (tester) async {
      final handler = FakeHandler()
        ..nowPlaying(track(7, title: 'Singappenney'));
      await openShell(tester, handler);
      expect(find.byType(Library), findsOneWidget);
      expect(miniCard, findsOneWidget);
      expect(navBar, findsOneWidget);
    }, respond: respond());

    clientTestWidgets(
      'back from a pushed screen returns to the tab, not out of the app',
      (tester) async {
        final handler = FakeHandler()
          ..nowPlaying(track(7, title: 'Singappenney'));
        await openShell(tester, handler);
        await tapAt(tester, find.byKey(const Key('browse-songs')));
        expect(find.byType(SongsBrowser), findsOneWidget);

        final popped = await tester.binding.handlePopRoute();
        // The page slides away over 300 ms.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(popped, isTrue, reason: 'the system back was handled');
        expect(find.byType(SongsBrowser), findsNothing);
        expect(find.byType(Library), findsOneWidget);
      },
      respond: respond(),
    );
  });

  group('with nothing loaded', () {
    for (final entry in screens.entries) {
      clientTestWidgets('${entry.key} shows the tab bar and no mini player', (
        tester,
      ) async {
        await openShell(tester, FakeHandler());
        await entry.value.go(tester);

        expect(find.byType(entry.value.is_), findsOneWidget);
        expect(miniCard, findsNothing);
        expect(navBar, findsOneWidget);
      }, respond: respond());
    }
  });
}
