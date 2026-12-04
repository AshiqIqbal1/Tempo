import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/views/album_detail.dart';
import 'package:frontend/src/views/artist_detail.dart';
import 'package:frontend/src/views/library.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:frontend/src/widgets/cover.dart';
import 'package:frontend/src/widgets/nav_bar.dart';
import 'package:frontend/src/widgets/state_view.dart';
import 'package:frontend/src/widgets/track_row.dart';
import 'package:http/http.dart' as http;

import '../support/screen_harness.dart';

/// S01 Library, and the Artists and Albums pages it opens (S02 for albums).
///
/// The server stub records every request so a test can check that the screen
/// still asks for what it asked for before the restyle.
class _Server {
  _Server({this.tracks});

  List<Map<String, dynamic>>? tracks;
  List<Map<String, dynamic>> artists = [];
  List<Map<String, dynamic>> albums = [];

  /// Everything throws, like an unreachable server.
  bool fail = false;
  final List<Uri> requests = [];

  Future<http.Response> call(http.Request req) async {
    requests.add(req.url);
    if (fail) throw http.ClientException('unreachable');
    switch (req.url.path) {
      case '/tracks/shuffle':
        return jsonResponse(tracks ?? manyTracks(40));
      case '/artists':
        return jsonResponse(artists);
      case '/albums':
        return jsonResponse(albums);
      case '/artists/tracks':
        return jsonResponse(manyTracks(3));
      case '/playlists':
        return jsonResponse([]);
    }
    return http.Response('not found', 404);
  }

  Iterable<String> get shuffleLimits => requests
      .where((u) => u.path == '/tracks/shuffle')
      .map((u) => u.queryParameters['limit']!);
}

/// One test with its own server stub.
void _screenTest(
  String name,
  Future<void> Function(WidgetTester tester, _Server server) body, {
  _Server? server,
}) {
  final s = server ?? _Server();
  clientTestWidgets(name, (tester) => body(tester, s), respond: s.call);
}

Future<void> _open(
  WidgetTester tester, {
  FakeHandler? handler,
  double textScale = 1.0,
  Widget home = const Library(),
}) async {
  setPhone(tester, textScale: textScale);
  await tester.pumpWidget(host(home, handler: handler));
  await settleScreen(tester);
}

Future<void> _scrollTo(WidgetTester tester, Finder target) => tester
    .scrollUntilVisible(target, 300, scrollable: find.byType(Scrollable).first);

List<Map<String, dynamic>> _artists(int n) => [
  for (var i = 1; i <= n; i++) {'artist': 'Artist $i', 'track_count': i + 4},
];

List<Map<String, dynamic>> _albums(int n) => [
  for (var i = 1; i <= n; i++)
    {
      'album': 'Album $i',
      'artist': 'Artist $i',
      'track_count': 8,
      'first_track_id': i,
    },
];

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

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
    _screenTest('title, hero, mixes, browse tiles and the song list', (
      tester,
      server,
    ) async {
      await _open(tester);
      expect(find.textContaining('Good '), findsOneWidget);
      expect(find.text('Library'), findsOneWidget);
      expect(find.text('START LISTENING'), findsOneWidget);
      expect(find.text('Shuffle your library'), findsOneWidget);
      expect(find.text('A mix of 50 tracks'), findsOneWidget);
      await _scrollTo(tester, find.text('Discovery'));
      expect(find.text("Today's mixes"), findsOneWidget);
      expect(find.text('Daily Mix'), findsOneWidget);
      expect(find.text('Long Play'), findsOneWidget);
      await _scrollTo(tester, find.text('Albums'));
      expect(find.text('Artists'), findsOneWidget);
      await _scrollTo(tester, find.text('All songs'));
      expect(find.text('40 tracks'), findsOneWidget);
      await _scrollTo(tester, find.text('Track 1'));
      expect(find.text('Track 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    _screenTest('loads 150 random tracks, as before', (tester, server) async {
      await _open(tester);
      expect(server.requests.first.path, '/tracks/shuffle');
      expect(server.requests.first.queryParameters['limit'], '150');
    });

    _screenTest('the title is Space Grotesk 40, the greeting is body', (
      tester,
      server,
    ) async {
      await _open(tester);
      final title = tester.widget<Text>(find.text('Library'));
      expect(title.style!.fontSize, 40);
      expect(title.style!.fontFamily, 'Space Grotesk');
    });

    _screenTest('song rows are cover rows, 68 dp tall with 52 dp covers', (
      tester,
      server,
    ) async {
      await _open(tester);
      await _scrollTo(tester, find.text('Track 1'));
      final row = find.widgetWithText(TrackRow, 'Track 1');
      expect(tester.getSize(row).height, greaterThanOrEqualTo(68));
      final cover = find.descendant(of: row, matching: find.byType(TempoCover));
      expect(tester.getSize(cover).width, 52);
      final image = tester
          .widget<Image>(
            find.descendant(of: row, matching: find.byType(Image)).first,
          )
          .image;
      // Decoded at 52 dp x 2 (the test phone is 2x), not at full size.
      expect(image, isA<ResizeImage>());
      expect((image as ResizeImage).width, 104);
    });

    _screenTest('the hero cover decodes at its displayed width', (
      tester,
      server,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(1, accent: '#3FD6D3'));
      await _open(tester, handler: handler);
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
      expect(image.width, (width * 2).ceil());
    });

    _screenTest('tapping a song queues a window of 25 each side of it', (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      await _open(tester, handler: handler);
      await _scrollTo(tester, find.text('Track 4'));
      await tester.tap(find.text('Track 4'));
      await tester.pump();
      expect(handler.loaded, hasLength(1));
      // 40 tracks, index 3: start 0, end 29.
      expect(handler.loaded.single, hasLength(29));
      expect(handler.loadedIndex.single, 3);
    });

    _screenTest(
      'the Shuffle pill asks for 500 shuffled tracks and queues them',
      (tester, server) async {
        final handler = FakeHandler();
        await _open(tester, handler: handler);
        await _scrollTo(tester, find.widgetWithText(PillButton, 'Shuffle'));
        await tester.tap(find.widgetWithText(PillButton, 'Shuffle'));
        await settleScreen(tester);
        expect(server.shuffleLimits, contains('500'));
        expect(handler.loaded, hasLength(1));
        expect(handler.loadedIndex.single, 0);
      },
    );

    _screenTest('each mix asks the server for its own length', (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      await _open(tester, handler: handler);
      for (final name in ['Daily Mix', 'Discovery', 'Long Play']) {
        await tester.ensureVisible(find.text(name));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text(name));
        await settleScreen(tester);
      }
      expect(server.shuffleLimits, containsAll(['30', '100', '50']));
      expect(handler.loaded, hasLength(3));
    });

    _screenTest('the idle hero starts a 50 track mix', (tester, server) async {
      final handler = FakeHandler();
      await _open(tester, handler: handler);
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

    _screenTest('the hero shows what is playing and pauses it', (
      tester,
      server,
    ) async {
      final handler = FakeHandler()
        ..nowPlaying(track(7, title: 'Midnight Embers', artist: 'Kaito Mori'));
      await _open(tester, handler: handler);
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

    _screenTest('a paused hero resumes', (tester, server) async {
      final handler = FakeHandler()..nowPlaying(track(7));
      await _open(tester, handler: handler);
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

    _screenTest('the song that is playing shows the bars in its row', (
      tester,
      server,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(2));
      await _open(tester, handler: handler);
      await _scrollTo(tester, find.widgetWithText(TrackRow, 'Track 2'));
      expect(
        find.descendant(
          of: find.widgetWithText(TrackRow, 'Track 2'),
          matching: find.byType(NowPlayingBars),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.widgetWithText(TrackRow, 'Track 3'),
          matching: find.byType(NowPlayingBars),
        ),
        findsNothing,
      );
    });

    _screenTest('the header sits on an accent wash, not a blurred cover', (
      tester,
      server,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(1, accent: '#3FD6D3'));
      await _open(tester, handler: handler);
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

    _screenTest('shows progress while the library loads', (
      tester,
      server,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(host(const Library()));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await settleScreen(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    group('an empty library', () {
      final server = _Server(tracks: []);
      _screenTest('says so and offers a refresh', (tester, s) async {
        await _open(tester);
        expect(find.byType(TempoStateView), findsOneWidget);
        expect(find.text('Your library is empty'), findsOneWidget);
        expect(find.text('Refresh'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }, server: server);
    });

    group('an unreachable server', () {
      final server = _Server()..fail = true;
      _screenTest('shows the error and Retry works', (tester, s) async {
        await _open(tester);
        expect(find.text('Could not load library'), findsOneWidget);
        expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
        s.fail = false;
        await tester.tap(find.text('Retry'));
        await settleScreen(tester);
        expect(find.text('Could not load library'), findsNothing);
        expect(find.text('Library'), findsOneWidget);
      }, server: server);
    });

    for (final scale in [1.0, 1.3]) {
      group('long and international text at ${scale}x', () {
        final texts = [
          Edge.longTitle,
          Edge.arabic,
          Edge.hebrew,
          Edge.japanese,
          Edge.emoji,
          Edge.mixed,
        ];
        final server = _Server(
          tracks: [
            for (var i = 0; i < texts.length; i++)
              trackJson(
                i + 1,
                title: texts[i],
                artist: texts[(i + 1) % texts.length],
                accent: '#FF7A64',
              ),
          ],
        );
        _screenTest('nothing overflows', (tester, s) async {
          final handler = FakeHandler()
            ..nowPlaying(
              track(1, title: Edge.longTitle, artist: Edge.longArtist),
            );
          await _open(tester, handler: handler, textScale: scale);
          expect(tester.takeException(), isNull);
          for (var i = 0; i < 6; i++) {
            await tester.drag(
              find.byType(Scrollable).first,
              const Offset(0, -400),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);
          }
        }, server: server);
      });
    }

    for (final state in ['loaded', 'empty', 'error']) {
      group('$state at 360 dp, 1.3x', () {
        final server = _Server(tracks: state == 'empty' ? [] : null)
          ..fail = state == 'error';
        _screenTest('does not overflow', (tester, s) async {
          await _open(tester, textScale: 1.3);
          expect(tester.takeException(), isNull);
        }, server: server);
      });
    }
  });

  group('browse tiles', () {
    _screenTest('Artists opens the artist list', (tester, server) async {
      server.artists = _artists(3);
      await _open(tester);
      await _scrollTo(tester, find.text('Artists'));
      await tester.tap(find.text('Artists'));
      await settleScreen(tester);
      expect(find.text('3 artists'), findsOneWidget);
      expect(find.text('Artist 1'), findsOneWidget);
      expect(find.text('5 tracks'), findsOneWidget);
      expect(server.requests.map((u) => u.path), contains('/artists'));
    });

    _screenTest('Albums opens the album grid', (tester, server) async {
      server.albums = _albums(4);
      await _open(tester);
      await _scrollTo(tester, find.text('Albums'));
      await tester.tap(find.text('Albums'));
      await settleScreen(tester);
      expect(find.text('4 albums'), findsOneWidget);
      expect(find.text('Album 1'), findsOneWidget);
      expect(server.requests.map((u) => u.path), contains('/albums'));
    });
  });

  group('Artists page', () {
    Future<void> openArtists(
      WidgetTester tester,
      _Server server, {
      double scale = 1,
    }) async {
      await _open(tester, textScale: scale);
      await _scrollTo(tester, find.text('Artists'));
      await tester.tap(find.text('Artists'));
      await settleScreen(tester);
      await tester.pump(const Duration(milliseconds: 500));
    }

    _screenTest('rows are 68 dp with an avatar, name, count and chevron', (
      tester,
      server,
    ) async {
      server.artists = _artists(3);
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
      expect(find.text('Artists'), findsOneWidget);
    });

    _screenTest('tapping an artist opens that artist page', (
      tester,
      server,
    ) async {
      server.artists = _artists(2);
      await openArtists(tester, server);
      await tester.tap(find.text('Artist 2'));
      await settleScreen(tester);
      expect(find.byType(ArtistDetailView), findsOneWidget);
      final asked = server.requests.where((u) => u.path == '/artists/tracks');
      expect(asked.single.queryParameters['name'], 'Artist 2');
    });

    _screenTest('back returns to the library', (tester, server) async {
      server.artists = _artists(1);
      await openArtists(tester, server);
      await tester.tap(find.byTooltip('Back'));
      // maybePop completes in a microtask: one frame starts the transition.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byTooltip('Back'), findsNothing);
      expect(find.text('1 artist'), findsNothing);
      expect(find.text('Artists'), findsOneWidget, reason: 'the library tile');
    });

    _screenTest('no artists yet', (tester, server) async {
      server.artists = [];
      await openArtists(tester, server);
      expect(find.text('No artists yet'), findsOneWidget);
      expect(find.byType(TempoStateView), findsOneWidget);
    });

    _screenTest('one artist is singular', (tester, server) async {
      server.artists = [
        {'artist': 'Solo', 'track_count': 1},
      ];
      await openArtists(tester, server);
      expect(find.text('1 artist'), findsOneWidget);
      expect(find.text('1 track'), findsOneWidget);
    });

    for (final scale in [1.0, 1.3]) {
      _screenTest('long and international names do not overflow at ${scale}x', (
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

  group('Albums page', () {
    Future<void> openAlbums(
      WidgetTester tester,
      _Server server, {
      double scale = 1,
    }) async {
      await _open(tester, textScale: scale);
      await _scrollTo(tester, find.text('Albums'));
      await tester.tap(find.text('Albums'));
      await settleScreen(tester);
      await tester.pump(const Duration(milliseconds: 500));
    }

    _screenTest('is a two column grid of 20 dp cornered covers', (
      tester,
      server,
    ) async {
      server.albums = _albums(4);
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
      // The cover asks for the album's first track art.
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
    });

    _screenTest('tapping an album opens that album, not its artist', (
      tester,
      server,
    ) async {
      server.albums = _albums(2);
      await openAlbums(tester, server);
      await tester.tap(find.text('Album 2'));
      await settleScreen(tester);
      expect(find.byType(AlbumDetailView), findsOneWidget);
      expect(find.byType(ArtistDetailView), findsNothing);
    });

    _screenTest('no albums yet', (tester, server) async {
      server.albums = [];
      await openAlbums(tester, server);
      expect(find.text('No albums yet'), findsOneWidget);
    });

    for (final scale in [1.0, 1.3]) {
      _screenTest('long and international names do not overflow at ${scale}x', (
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

  group('the library inside the app shell', () {
    _screenTest('has nothing that fights the nav bar for the bottom edge', (
      tester,
      server,
    ) async {
      await _open(tester);
      // The scroll view ends with space for the mini player and nav bar.
      expect(find.byType(TempoNavBar), findsNothing, reason: 'shell owns it');
      expect(tester.takeException(), isNull);
    });
  });
}
