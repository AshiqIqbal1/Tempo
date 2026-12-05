import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/views/album_detail.dart';
import 'package:tempo/src/views/library.dart';
import 'package:tempo/src/views/playlists.dart';
import 'package:tempo/src/views/songs.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';

import '../support/library_server.dart';
import '../support/screen_harness.dart';

/// The Library page the captain built on the Lavish board ("Where you left
/// off"): Good evening and the large Library title, Continue listening as a
/// tall card, Recently added and Artists as rows, Browse as a Cover shelf
/// (Artists, Albums, Songs, Playlists), eight Recommendations as a grid, all
/// on the Deeper wash over Dark grey. There is no top bar and no chip row.
void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  /// Tracks on [n] different albums, in the order the server shuffled them.
  List<Map<String, dynamic>> tracksOnAlbums(int n, {int perAlbum = 2}) => [
    for (var a = 1; a <= n; a++)
      for (var k = 0; k < perAlbum; k++)
        trackJson(
          a * 10 + k,
          title: 'Song $a.$k',
          artist: 'Artist $a',
          album: 'Pick $a',
        ),
  ];

  LibraryServer fullServer() =>
      LibraryServer(
          tracks: tracksOnAlbums(20),
          albums: libraryAlbums(12),
          artists: libraryArtists(8),
        )
        ..playlists = [
          {'id': 1, 'name': 'Road Trip', 'track_count': 12},
          {'id': 2, 'name': 'Late Night', 'track_count': 8},
          {'id': 3, 'name': 'Gym', 'track_count': 5},
        ];

  Future<void> open(
    WidgetTester tester,
    LibraryServer server, {
    FakeHandler? handler,
    double width = 390,
    double height = 2400,
    Key? boundary,
  }) async {
    setPhone(tester, width: width, height: height);
    Widget page = const Library();
    if (boundary != null) page = RepaintBoundary(key: boundary, child: page);
    await tester.pumpWidget(host(page, handler: handler));
    await settleScreen(tester);
  }

  double top(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;
  double left(WidgetTester tester, Finder f) => tester.getTopLeft(f).dx;

  Finder keyed(String prefix) => find.byWidgetPredicate(
    (w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith(prefix),
  );

  Finder recommendations() => keyed('recommendation-');

  void libraryTest(
    String name,
    Future<void> Function(WidgetTester tester, LibraryServer server) body, {
    LibraryServer? server,
  }) {
    final s = server ?? fullServer();
    clientTestWidgets(name, (tester) => body(tester, s), respond: s.call);
  }

  group('the order of the page', () {
    libraryTest('greeting, title, Continue, Recently added, Artists, Browse, '
        'Recommendations', (tester, server) async {
      await open(tester, server);
      final greeting = top(tester, find.textContaining('Good '));
      final title = top(tester, find.text('Library'));
      final hero = top(tester, find.byKey(const Key('library-hero')));
      final recent = top(tester, find.text('Recently added'));
      final artists = top(tester, find.text('Artists').first);
      final browse = top(tester, find.text('Browse'));
      final picks = top(tester, find.text('Recommendations'));

      expect(greeting, lessThan(title));
      expect(title, lessThan(hero));
      expect(hero, lessThan(recent));
      expect(recent, lessThan(artists));
      expect(artists, lessThan(browse));
      expect(browse, lessThan(picks));
      expect(tester.takeException(), isNull);
    });

    libraryTest('Recently added comes before Artists, and both before Browse', (
      tester,
      server,
    ) async {
      await open(tester, server);
      // The row titles, not the Artists card on the shelf.
      final rowTitles = find.byWidgetPredicate(
        (w) =>
            w is Semantics &&
            w.properties.header == true &&
            w.child is Text &&
            ((w.child! as Text).data == 'Recently added' ||
                (w.child! as Text).data == 'Artists' ||
                (w.child! as Text).data == 'Browse' ||
                (w.child! as Text).data == 'Recommendations'),
      );
      final titles = [
        for (final e in rowTitles.evaluate())
          ((e.widget as Semantics).child! as Text).data!,
      ];
      expect(titles, [
        'Recently added',
        'Artists',
        'Browse',
        'Recommendations',
      ]);
    });

    libraryTest('the title is the large Library title, under the greeting', (
      tester,
      server,
    ) async {
      await open(tester, server);
      final title = tester.widget<Text>(find.text('Library'));
      expect(title.style!.fontSize, 40);
      expect(title.style!.fontFamily, 'Space Grotesk');
      expect(find.textContaining('Good '), findsOneWidget);
    });
  });

  group('no top bar and no chip row', () {
    libraryTest('no chips anywhere on the page', (tester, server) async {
      await open(tester, server);
      expect(find.byType(Chip), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byType(FilterChip), findsNothing);
      expect(find.byType(ActionChip), findsNothing);
      expect(find.byType(InputChip), findsNothing);
      for (final label in ['Songs', 'Playlists']) {
        // The words are on the shelf, as cards, never as a row of chips.
        expect(
          find.ancestor(of: find.text(label), matching: find.byType(Chip)),
          findsNothing,
          reason: label,
        );
      }
    });

    libraryTest(
      'the greeting is the first thing on the page: no bar above it',
      (tester, server) async {
        await open(tester, server);
        final greeting = top(tester, find.textContaining('Good '));
        // Nothing is drawn above the greeting but the status bar space.
        expect(greeting, lessThan(80));
        expect(find.byType(AppBar), findsNothing);
        expect(find.byTooltip('Settings'), findsNothing);
        expect(find.byIcon(Icons.person_rounded), findsNothing);
        expect(find.byIcon(Icons.person_outline_rounded), findsNothing);
      },
    );

    libraryTest('the filter words are not a tab row under the title', (
      tester,
      server,
    ) async {
      await open(tester, server);
      expect(find.byType(TabBar), findsNothing);
      expect(find.byType(SegmentedButton<int>), findsNothing);
    });
  });

  group('Continue listening', () {
    libraryTest('is a tall card straight under the title', (
      tester,
      server,
    ) async {
      await open(tester, server);
      final hero = find.byKey(const Key('library-hero'));
      expect(tester.getSize(hero).height, greaterThanOrEqualTo(196));
      expect(tester.getSize(hero).width, 390 - 2 * 16);
      final titleBottom = tester.getBottomLeft(find.text('Library')).dy;
      expect(top(tester, hero) - titleBottom, lessThan(32));
    });

    libraryTest('shows what is playing', (tester, server) async {
      final handler = FakeHandler()
        ..nowPlaying(track(7, title: 'Nenjukkule', artist: 'A.R. Rahman'));
      await open(tester, server, handler: handler);
      expect(find.text('CONTINUE LISTENING'), findsOneWidget);
      expect(find.text('Nenjukkule'), findsWidgets);
    });
  });

  group('Browse, a Cover shelf', () {
    Finder card(String name) => find.byKey(Key('browse-$name'));

    libraryTest('has Artists, Albums, Songs and Playlists, in that order', (
      tester,
      server,
    ) async {
      await open(tester, server);
      final xs = [
        for (final n in ['artists', 'albums', 'songs', 'playlists'])
          left(tester, card(n)),
      ];
      expect(xs, [...xs]..sort());
      expect(xs.toSet(), hasLength(4));
      // Same row.
      final ys = {
        for (final n in ['artists', 'albums', 'songs', 'playlists'])
          top(tester, card(n)),
      };
      expect(ys, hasLength(1));
    });

    libraryTest('the shelf scrolls sideways, as a row of cover cards', (
      tester,
      server,
    ) async {
      await open(tester, server, width: 360);
      final shelf = find.byKey(const Key('browse-shelf'));
      expect(shelf, findsOneWidget);
      final scrollable = find.descendant(
        of: shelf,
        matching: find.byType(Scrollable),
      );
      expect(scrollable, findsOneWidget);
      expect(
        tester.state<ScrollableState>(scrollable).axisDirection,
        AxisDirection.right,
      );
      // 136 dp cards: two and a bit show at 360 dp wide.
      expect(tester.getSize(card('artists')).width, 136);
    });

    libraryTest('each card names itself and says what is behind it', (
      tester,
      server,
    ) async {
      await open(tester, server);
      String? text(String name, String t) =>
          find
              .descendant(of: card(name), matching: find.text(t))
              .evaluate()
              .isEmpty
          ? null
          : t;
      expect(text('artists', 'Artists'), 'Artists');
      expect(text('artists', '8 artists'), '8 artists');
      expect(text('albums', 'Albums'), 'Albums');
      expect(text('albums', '12 albums'), '12 albums');
      expect(text('songs', 'Songs'), 'Songs');
      expect(text('songs', 'All songs'), 'All songs');
      expect(text('playlists', 'Playlists'), 'Playlists');
      expect(text('playlists', '3 playlists'), '3 playlists');
    });

    libraryTest('one of anything is singular', (tester, server) async {
      server
        ..albums = libraryAlbums(1)
        ..artists = libraryArtists(1)
        ..playlists = [
          {'id': 1, 'name': 'Only', 'track_count': 1},
        ];
      await open(tester, server);
      expect(
        find.descendant(of: card('albums'), matching: find.text('1 album')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card('artists'), matching: find.text('1 artist')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: card('playlists'),
          matching: find.text('1 playlist'),
        ),
        findsOneWidget,
      );
    });

    libraryTest('the Artists card is four round covers, the others square', (
      tester,
      server,
    ) async {
      await open(tester, server);
      final artistCovers = tester
          .widgetList<TempoCover>(
            find.descendant(
              of: card('artists'),
              matching: find.byType(TempoCover),
            ),
          )
          .toList();
      expect(artistCovers, hasLength(4));
      expect(artistCovers.every((c) => c.circle), isTrue);
      for (final name in ['albums', 'songs', 'playlists']) {
        final covers = tester
            .widgetList<TempoCover>(
              find.descendant(
                of: card(name),
                matching: find.byType(TempoCover),
              ),
            )
            .toList();
        expect(covers, hasLength(4), reason: name);
        expect(covers.every((c) => !c.circle), isTrue, reason: name);
      }
    });

    libraryTest('Artists opens the full artist list', (tester, server) async {
      await open(tester, server);
      await tester.tap(card('artists'));
      await settleScreen(tester);
      expect(find.byType(ArtistBrowser), findsOneWidget);
    });

    libraryTest('Albums opens the full album list', (tester, server) async {
      await open(tester, server);
      await tester.tap(card('albums'));
      await settleScreen(tester);
      expect(find.byType(AlbumBrowser), findsOneWidget);
    });

    libraryTest('Songs opens the full song list', (tester, server) async {
      await open(tester, server);
      await tester.ensureVisible(card('songs'));
      await tester.tap(card('songs'));
      await settleScreen(tester);
      expect(find.byType(SongsBrowser), findsOneWidget);
    });

    libraryTest('Playlists opens the playlist list', (tester, server) async {
      await open(tester, server);
      await tester.ensureVisible(card('playlists'));
      await tester.tap(card('playlists'));
      await settleScreen(tester);
      expect(find.byType(PlaylistsView), findsOneWidget);
    });

    libraryTest(
      'an empty library still shows all four cards',
      (tester, server) async {
        server
          ..albums = []
          ..artists = [];
        await open(tester, server);
        for (final n in ['artists', 'albums', 'songs', 'playlists']) {
          expect(card(n), findsOneWidget, reason: n);
        }
        expect(tester.takeException(), isNull);
      },
      server: LibraryServer(tracks: tracksOnAlbums(3)),
    );
  });

  group('Recommendations, eight picks as a grid', () {
    libraryTest('shows eight picks, two to a row', (tester, server) async {
      await open(tester, server);
      expect(find.text('Recommendations'), findsOneWidget);
      expect(recommendations(), findsNWidgets(8));
      final tops = <double>{};
      final lefts = <double>{};
      for (final e in recommendations().evaluate()) {
        final f = find.byWidget(e.widget);
        tops.add(top(tester, f));
        lefts.add(left(tester, f));
      }
      expect(lefts, hasLength(2), reason: 'two columns');
      expect(tops, hasLength(4), reason: 'four rows');
    });

    libraryTest('each pick is a cover and a title, 60 dp tall', (
      tester,
      server,
    ) async {
      await open(tester, server);
      final first = recommendations().first;
      expect(tester.getSize(first).height, 60);
      final cover = tester.widget<TempoCover>(
        find.descendant(of: first, matching: find.byType(TempoCover)),
      );
      expect(cover.size, 60);
      expect(
        find.descendant(of: first, matching: find.textContaining('Pick ')),
        findsOneWidget,
      );
    });

    libraryTest('the picks come from the shuffled library, one per album', (
      tester,
      server,
    ) async {
      await open(tester, server);
      final titles = [
        for (final e in recommendations().evaluate())
          ((find
                      .descendant(
                        of: find.byWidget(e.widget),
                        matching: find.textContaining('Pick '),
                      )
                      .evaluate()
                      .first
                      .widget)
                  as Text)
              .data!,
      ];
      expect(titles, [for (var i = 1; i <= 8; i++) 'Pick $i']);
      expect(titles.toSet(), hasLength(8), reason: 'no album twice');
    });

    libraryTest(
      'fewer albums than eight shows fewer picks',
      (tester, server) async {
        await open(tester, server);
        expect(recommendations(), findsNWidgets(3));
      },
      server: LibraryServer(tracks: tracksOnAlbums(3)),
    );

    libraryTest('tapping a pick opens that album', (tester, server) async {
      await open(tester, server);
      await tester.tap(recommendations().at(2));
      await settleScreen(tester);
      expect(find.byType(AlbumDetailView), findsOneWidget);
      expect(find.text('Pick 3'), findsWidgets);
    });

    libraryTest('the playing album is marked in the accent', (
      tester,
      server,
    ) async {
      final handler = FakeHandler()
        ..nowPlaying(
          track(41, title: 'Song 4.1', artist: 'Artist 4', album: 'Pick 4'),
        );
      await open(tester, server, handler: handler);
      final title = tester.widget<Text>(
        find.descendant(
          of: recommendations().at(3),
          matching: find.textContaining('Pick '),
        ),
      );
      final accent = tester.element(recommendations().at(3)).accent.color;
      expect(title.style!.color, accent);
      final other = tester.widget<Text>(
        find.descendant(
          of: recommendations().at(0),
          matching: find.textContaining('Pick '),
        ),
      );
      expect(other.style!.color, isNot(accent));
    });

    libraryTest(
      'a long album title stays on two lines with an ellipsis',
      (tester, server) async {
        server.tracks = [
          trackJson(1, album: Edge.longTitle, artist: Edge.longArtist),
        ];
        await open(tester, server, width: 320);
        final title = tester.widget<Text>(
          find.descendant(
            of: recommendations().first,
            matching: find.text(Edge.longTitle),
          ),
        );
        expect(title.maxLines, 2);
        expect(title.overflow, TextOverflow.ellipsis);
        expect(tester.takeException(), isNull);
      },
      server: LibraryServer(tracks: tracksOnAlbums(1)),
    );
  });

  group('the background is the Deeper wash over Dark grey', () {
    test('the wash tokens are the board numbers', () {
      const w = TempoTokens.wash;
      expect(w.deepHeight, 760);
      expect(w.deepTop, 0.5);
      expect(w.deepMid, 0.16);
      expect(w.deepMidStop, 0.55);
    });

    libraryTest('the page is painted on #121216 below the wash', (
      tester,
      server,
    ) async {
      final boundary = GlobalKey();
      await open(tester, server, height: 1000, boundary: boundary);
      final image = await tester.runAsync(() async {
        final render = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(boundary),
        );
        final img = await render.toImage(pixelRatio: 1);
        final bytes = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        return (img.width, bytes!);
      });
      final (width, bytes) = image!;
      int px(int x, int y) {
        final i = (y * width + x) * 4;
        return 0xFF000000 |
            (bytes.getUint8(i) << 16) |
            (bytes.getUint8(i + 1) << 8) |
            bytes.getUint8(i + 2);
      }

      // Far left edge: nothing but the page and the wash is drawn there.
      expect(px(2, 900), 0xFF121216, reason: 'Dark grey, not black');
      expect(px(2, 990), 0xFF121216);
      expect(px(2, 761), 0xFF121216, reason: 'the wash has ended');

      int channel(int c, int shift) => (c >> shift) & 0xFF;
      void near(int actual, Color expected, String reason) {
        final e = expected.toARGB32();
        for (final shift in [16, 8, 0]) {
          expect(
            channel(actual, shift),
            closeTo(channel(e, shift), 4),
            reason: '$reason (shift $shift)',
          );
        }
      }

      const bg = Color(0xFF121216);
      const accent = Color(0xFFFF5A36);
      near(
        px(2, 1),
        Color.alphaBlend(accent.withValues(alpha: 0.5), bg),
        'top of the wash',
      );
      near(
        px(2, 418),
        Color.alphaBlend(accent.withValues(alpha: 0.16), bg),
        'the middle stop, 55 percent down',
      );
    });

    libraryTest('the wash scrolls up with the page and fades out', (
      tester,
      server,
    ) async {
      await open(tester, server, height: 700);
      final wash = find.byKey(const Key('deeper-wash'));
      expect(tester.getTopLeft(wash).dy, 0, reason: 'at the top of the page');
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -300));
      await tester.pump();
      expect(
        tester.getTopLeft(wash).dy,
        closeTo(-300, 1),
        reason: 'it moved up as much as the page did',
      );
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
      await tester.pump();
      expect(tester.getTopLeft(wash).dy, closeTo(0, 1), reason: 'and back');
    });

    libraryTest('the scaffold behind the page is Dark grey too', (
      tester,
      server,
    ) async {
      await open(tester, server);
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
      expect(
        scaffold.backgroundColor,
        isNull,
        reason: 'it comes from the theme',
      );
      expect(
        Theme.of(
          tester.element(find.byType(Scaffold).first),
        ).scaffoldBackgroundColor.toARGB32(),
        0xFF121216,
      );
    });
  });

  group('states', () {
    libraryTest('while the lists load the rows show placeholders, no error', (
      tester,
      server,
    ) async {
      server
        ..albumsGate = Completer<void>()
        ..albums = libraryAlbums(3);
      await open(tester, server);
      expect(find.byKey(const Key('recent-loading')), findsOneWidget);
      expect(find.text('Could not load albums'), findsNothing);
      for (final n in ['artists', 'albums', 'songs', 'playlists']) {
        expect(find.byKey(Key('browse-$n')), findsOneWidget, reason: n);
      }
      server.albumsGate!.complete();
      await settleScreen(tester);
      expect(find.byKey(const Key('recent-loading')), findsNothing);
    });

    for (final size in const [(320.0, 568.0), (360.0, 640.0), (390.0, 844.0)]) {
      libraryTest(
        'a ${size.$1.toInt()} x ${size.$2.toInt()} phone does not overflow',
        (tester, server) async {
          await open(tester, server, width: size.$1, height: size.$2);
          expect(tester.takeException(), isNull);
          for (var i = 0; i < 5; i++) {
            await tester.drag(
              find.byType(CustomScrollView),
              const Offset(0, -400),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);
          }
        },
      );
    }

    libraryTest(
      'a large system font does not overflow the picks or the shelf',
      (tester, server) async {
        setPhone(tester, width: 360, height: 2600, textScale: 1.6);
        await tester.pumpWidget(host(const Library()));
        await settleScreen(tester);
        expect(tester.takeException(), isNull);
        expect(recommendations(), findsNWidgets(8));
      },
    );

    libraryTest('pull to refresh reloads the picks too', (
      tester,
      server,
    ) async {
      await open(tester, server, height: 800);
      final before = server.to('/tracks/shuffle').length;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
      await tester.pump();
      await settleScreen(tester);
      expect(server.to('/tracks/shuffle').length, greaterThan(before));
    });
  });

  group('the artist image', () {
    libraryTest('an artist circle shows a cover of theirs, round', (
      tester,
      server,
    ) async {
      await open(tester, server);
      final circle = tester.widget<TempoCover>(
        find.descendant(
          of: find.byKey(const Key('artist-circle-Artist 2')),
          matching: find.byType(TempoCover),
        ),
      );
      expect(circle.circle, isTrue);
      // libraryAlbums gives Artist 2 the album whose first track is 1.
      expect(circle.url, endsWith('/tracks/1/art/thumbnail'));
    });

    libraryTest('an artist with no album keeps the accent tile', (
      tester,
      server,
    ) async {
      server.albums = [];
      await open(tester, server);
      final circle = tester.widget<TempoCover>(
        find.descendant(
          of: find.byKey(const Key('artist-circle-Artist 2')),
          matching: find.byType(TempoCover),
        ),
      );
      expect(circle.url, isNull);
    });
  });
}
