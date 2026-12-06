import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/album_detail.dart';
import 'package:tempo/src/widgets/album_artist_section.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/track_row.dart';
import 'package:tempo/src/widgets/wash.dart';

import '../support/screen_harness.dart';

/// The Album page as the owner settled it on the layout board: a top row with
/// the back arrow and ALBUM and the year in the middle, a smaller cover, the
/// album name at display size with the artist and song count under it, Play
/// and Shuffle pills, numbered songs with their lengths, then the artist card
/// and More from the artist, all on the Deeper wash.
///
/// The fixture is the real Kadal album from the owner's library.
void main() {
  const kadal = 'Kadal (Original Motion Picture Soundtrack)';
  const rahman = 'A. R. Rahman';
  const c = TempoTokens.colors;

  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  List<Map<String, dynamic>> kadalSongs() => [
    for (final (i, s) in [
      ('Magudi Magudi', 211.0),
      ('Moongil Thottam', 275.0),
      ('Nenjukkule', 290.0),
      ('Adiye', 302.0),
    ].indexed)
      trackJson(
        i + 1,
        title: s.$1,
        artist: rahman,
        album: kadal,
        duration: s.$2,
        accent: '#CF715E',
      ),
  ];

  Map<String, dynamic> albumJson(
    String title,
    int year,
    int firstTrack, {
    String artist = rahman,
    int count = 4,
  }) => {
    'album': title,
    'artist': artist,
    'track_count': count,
    'year': year,
    'first_track_id': firstTrack,
  };

  Map<String, Object?> library({
    List<Map<String, dynamic>>? songs,
    List<Map<String, dynamic>>? albums,
  }) => {
    '/albums/tracks': songs ?? kadalSongs(),
    '/albums':
        albums ??
        [
          albumJson(kadal, 2012, 1),
          albumJson('O Kadhal Kanmani', 2015, 20),
          albumJson('Silunu Oru Kadhal', 2006, 30),
        ],
    '/artists': [
      {'artist': rahman, 'track_count': 30},
    ],
    '/playlists': <Object?>[],
  };

  // What the server answers, set by [withServer] and swapped by [open].
  var live = <String, Object?>{};

  Future<FakeHandler> open(
    WidgetTester tester,
    Map<String, Object?> server, {
    int? year = 2012,
    String artist = rahman,
    FakeHandler? handler,
    double width = 390,
    double height = 844,
    double textScale = 1,
    String album = kadal,
  }) async {
    live = server;
    final h = handler ?? FakeHandler();
    setPhone(
      tester,
      width: width,
      height: height,
      textScale: textScale,
      dpr: 1,
    );
    await tester.pumpWidget(
      host(
        AlbumDetailView(album: album, artist: artist, year: year),
        handler: h,
      ),
    );
    await settleScreen(tester);
    return h;
  }

  void withServer(
    String name,
    Map<String, Object?> Function() server,
    Future<void> Function(WidgetTester tester, Map<String, Object?> server)
    body,
  ) {
    clientTestWidgets(name, (tester) {
      live = server();
      return body(tester, live);
    }, respond: (r) => routes(live)(r));
  }

  group('top row', () {
    withServer(
      'the back arrow, then ALBUM and the year in the middle',
      library,
      (tester, server) async {
        await open(tester, server);
        expect(find.text('ALBUM · 2012'), findsOneWidget);
        final back = find.byTooltip('Back');
        expect(tester.getSize(back), const Size(48, 48));
        expect(tester.getTopLeft(back).dx, 8);
        final label = find.text('ALBUM · 2012');
        expect(tester.getCenter(label).dx, closeTo(195, 0.5));
        // On the same line as the arrow.
        expect(
          tester.getCenter(label).dy,
          closeTo(tester.getCenter(back).dy, 1),
        );
      },
    );

    withServer(
      'the label is the small caps label in the on-wash colour',
      library,
      (tester, server) async {
        await open(tester, server);
        final style = tester.widget<Text>(find.text('ALBUM · 2012')).style!;
        expect(style.fontSize, 12);
        expect(style.fontWeight, FontWeight.w600);
        expect(style.color, c.onWash);
      },
    );

    withServer(
      'an album with no year says just ALBUM',
      () => library(albums: []),
      (tester, server) async {
        await open(tester, server, year: null);
        expect(find.text('ALBUM'), findsOneWidget);
        expect(
          find.textContaining('·'),
          findsOneWidget,
          reason: 'the artist line',
        );
      },
    );

    withServer('a year of 0 means unknown, so it is left out', library, (
      tester,
      server,
    ) async {
      await open(tester, server, year: 0);
      expect(find.text('ALBUM'), findsOneWidget);
      expect(find.textContaining('ALBUM ·'), findsNothing);
    });

    withServer(
      'with no year given it reads the year from the album list',
      library,
      (tester, server) async {
        await open(tester, server, year: null);
        expect(find.text('ALBUM · 2012'), findsOneWidget);
      },
    );

    withServer('the back arrow leaves the page', library, (
      tester,
      server,
    ) async {
      setPhone(tester, dpr: 1, width: 390, height: 844);
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        const AlbumDetailView(album: kadal, artist: rahman),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await settleScreen(tester);
      expect(find.byType(AlbumDetailView), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(AlbumDetailView), findsNothing);
    });
  });

  group('cover', () {
    withServer(
      'is 150 square with a 22 radius, centred under the top row',
      library,
      (tester, server) async {
        await open(tester, server);
        final cover = find.byKey(const Key('album-cover'));
        expect(tester.getSize(cover), const Size(150, 150));
        expect(tester.getCenter(cover).dx, closeTo(195, 0.5));
        final box = tester.widget<DecoratedBox>(cover);
        final decoration = box.decoration as BoxDecoration;
        expect(decoration.borderRadius, BorderRadius.circular(22));
        expect(decoration.boxShadow, isNotEmpty);
        final label = find.text('ALBUM · 2012');
        expect(
          tester.getTopLeft(cover).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(label).dy),
        );
      },
    );
  });

  group('title', () {
    withServer(
      'is the album name at display size with the artist line under it',
      library,
      (tester, server) async {
        await open(tester, server);
        final title = find.text(kadal);
        final text = tester.widget<Text>(title);
        expect(text.style!.fontSize, 40);
        expect(text.style!.height, closeTo(44 / 40, 0.001));
        expect(text.maxLines, 3);
        expect(tester.getTopLeft(title).dx, 16);
        final artistLine = find.text('$rahman · 4 songs');
        expect(artistLine, findsOneWidget);
        expect(
          tester.getTopLeft(artistLine).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(title).dy),
        );
        expect(tester.getTopLeft(artistLine).dx, 16);
      },
    );

    withServer('has no round Play button', library, (tester, server) async {
      await open(tester, server);
      expect(find.byType(PlayFab), findsNothing);
    });

    withServer('a very long name stops at three lines', library, (
      tester,
      server,
    ) async {
      final long = 'An Album Name That Goes On ${'and on ' * 30}forever';
      await open(tester, {
        ...server,
        '/albums/tracks': [
          trackJson(1, title: 'One', artist: rahman, album: long),
        ],
      }, album: long);
      final size = tester.getSize(find.text(long));
      expect(size.height, lessThanOrEqualTo(3 * 44 + 0.5));
      expect(tester.takeException(), isNull);
    });

    withServer(
      'one song is "1 song"',
      () => library(
        songs: [trackJson(1, title: 'Only', artist: rahman, album: kadal)],
      ),
      (tester, server) async {
        await open(tester, server);
        expect(find.text('$rahman · 1 song'), findsOneWidget);
      },
    );
  });

  group('Play and Shuffle', () {
    Finder pill(String label) => find.widgetWithText(PillButton, label);

    withServer(
      'two 52 px pills, 12 px apart, filling the width between the gutters',
      library,
      (tester, server) async {
        await open(tester, server);
        final play = pill('Play');
        final shuffle = pill('Shuffle');
        expect(play, findsOneWidget);
        expect(shuffle, findsOneWidget);
        expect(tester.getSize(play).height, 52);
        expect(tester.getSize(shuffle).height, 52);
        expect(tester.getTopLeft(play).dx, 16);
        expect(tester.getTopRight(shuffle).dx, 390 - 16);
        expect(tester.getTopLeft(shuffle).dx - tester.getTopRight(play).dx, 12);
        expect(tester.getSize(play).width, tester.getSize(shuffle).width);
        expect(tester.getTopLeft(play).dy, tester.getTopLeft(shuffle).dy);
      },
    );

    withServer(
      'Play is the accent pill and Shuffle the tonal one, each with an icon',
      library,
      (tester, server) async {
        await open(tester, server);
        final play = tester.widget<PillButton>(pill('Play'));
        final shuffle = tester.widget<PillButton>(pill('Shuffle'));
        expect(play.primary, isTrue);
        expect(play.tonal, isFalse);
        expect(play.icon, Icons.play_arrow_rounded);
        expect(shuffle.tonal, isTrue);
        expect(shuffle.icon, Icons.shuffle_rounded);
      },
    );

    withServer('sit between the title and the songs', library, (
      tester,
      server,
    ) async {
      await open(tester, server);
      final line = find.text('$rahman · 4 songs');
      expect(
        tester.getTopLeft(pill('Play')).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(line).dy),
      );
      expect(
        tester.getTopLeft(find.text('Magudi Magudi')).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(pill('Play')).dy),
      );
    });

    withServer('Play queues the whole album from the first song', library, (
      tester,
      server,
    ) async {
      final handler = await open(tester, server);
      await tester.tap(pill('Play'));
      await settleScreen(tester);
      expect(handler.loaded, hasLength(1));
      expect(handler.loaded.single.map((t) => t.id), [1, 2, 3, 4]);
      expect(handler.loadedIndex, [0]);
    });

    withServer('Play puts shuffle back off when it was on', library, (
      tester,
      server,
    ) async {
      final handler = _ShuffleHandler()..shuffleOn = true;
      await open(tester, server, handler: handler);
      await tester.tap(pill('Play'));
      await settleScreen(tester);
      expect(handler.shuffleOn, isFalse);
      expect(handler.loadedIndex, [0]);
    });

    withServer('Play leaves shuffle alone when it was already off', library, (
      tester,
      server,
    ) async {
      final handler = _ShuffleHandler();
      await open(tester, server, handler: handler);
      await tester.tap(pill('Play'));
      await settleScreen(tester);
      expect(handler.shuffleCalls, isEmpty);
    });

    withServer(
      'Shuffle queues the whole album, starts on one of its songs and turns shuffle on',
      library,
      (tester, server) async {
        final handler = _ShuffleHandler();
        await open(tester, server, handler: handler);
        await tester.tap(pill('Shuffle'));
        await settleScreen(tester);
        expect(handler.loaded, hasLength(1));
        expect(handler.loaded.single.map((t) => t.id), [1, 2, 3, 4]);
        expect(handler.loadedIndex.single, inInclusiveRange(0, 3));
        expect(handler.shuffleCalls, [true]);
        expect(handler.shuffleOn, isTrue);
      },
    );

    withServer('Shuffle does not always start on the first song', library, (
      tester,
      server,
    ) async {
      final starts = <int>{};
      for (var i = 0; i < 12; i++) {
        final handler = _ShuffleHandler();
        await open(tester, server, handler: handler);
        await tester.tap(pill('Shuffle'));
        await settleScreen(tester);
        starts.add(handler.loadedIndex.single);
        await tester.pumpWidget(const SizedBox());
      }
      expect(starts.length, greaterThan(1));
    });

    withServer(
      'with one song, Shuffle plays that song',
      () => library(
        songs: [trackJson(1, title: 'Only', artist: rahman, album: kadal)],
      ),
      (tester, server) async {
        final handler = _ShuffleHandler();
        await open(tester, server, handler: handler);
        await tester.tap(pill('Shuffle'));
        await settleScreen(tester);
        expect(handler.loaded.single.map((t) => t.id), [1]);
        expect(handler.loadedIndex, [0]);
      },
    );
  });

  group('songs', () {
    withServer('each row shows its length at the right', library, (
      tester,
      server,
    ) async {
      await open(tester, server);
      for (final time in ['3:31', '4:35', '4:50', '5:02']) {
        expect(find.text(time), findsOneWidget, reason: time);
      }
      final time = find.text('3:31');
      expect(tester.getTopRight(time).dx, closeTo(390 - 16, 0.5));
      final row = find.ancestor(
        of: find.text('Magudi Magudi'),
        matching: find.byType(TrackRow),
      );
      expect(tester.getCenter(time).dy, closeTo(tester.getCenter(row).dy, 1));
    });

    withServer('the length is a quiet tabular number', library, (
      tester,
      server,
    ) async {
      await open(tester, server);
      final style = tester.widget<Text>(find.text('3:31')).style!;
      expect(style.fontSize, 13);
      expect(style.color, c.textSecondary);
      expect(style.fontFeatures, contains(const FontFeature.tabularFigures()));
    });

    withServer(
      'the numbers, titles and artist lines are still there',
      library,
      (tester, server) async {
        await open(tester, server);
        for (final n in ['1', '2', '3', '4']) {
          expect(find.text(n), findsWidgets);
        }
        expect(find.text('Moongil Thottam'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(TrackRow),
            matching: find.text(rahman),
          ),
          findsNWidgets(4),
        );
      },
    );

    withServer('a song that plays now keeps its bars and its length', library, (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      await open(tester, server, handler: handler);
      handler.nowPlaying(
        TrackModel.tryParse(kadalSongs()[2])!,
        queue: [for (final j in kadalSongs()) TrackModel.tryParse(j)!],
      );
      await settleScreen(tester);
      expect(find.byType(NowPlayingBars), findsOneWidget);
      expect(find.text('4:50'), findsOneWidget);
    });

    withServer('tapping a song plays the album from that song', library, (
      tester,
      server,
    ) async {
      final handler = await open(tester, server);
      await tester.tap(find.text('Nenjukkule'));
      await settleScreen(tester);
      expect(handler.loaded.single.map((t) => t.id), [1, 2, 3, 4]);
      expect(handler.loadedIndex, [2]);
    });

    withServer(
      'pressing and holding a song still adds it to a playlist',
      library,
      (tester, server) async {
        await open(tester, server);
        await tester.longPress(find.text('Adiye'));
        await settleScreen(tester);
        expect(find.text('Add to playlist'), findsOneWidget);
      },
    );

    withServer(
      'a long song title and its length do not overflow at 2x text',
      library,
      (tester, server) async {
        await open(tester, {
          ...server,
          '/albums/tracks': [
            trackJson(
              1,
              title: Edge.longTitle,
              artist: Edge.longArtist,
              album: kadal,
              duration: 3725,
            ),
            trackJson(2, title: 'Short', artist: rahman, album: kadal),
          ],
        }, textScale: 2);
        expect(find.text('1:02:05'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('background', () {
    withServer('is the Deeper wash, not the 420 px top wash', library, (
      tester,
      server,
    ) async {
      await open(tester, server);
      expect(find.byKey(const Key('deeper-wash')), findsOneWidget);
      final wash = tester.widget<AccentWash>(find.byType(AccentWash));
      expect(wash.height, isNull, reason: 'the header wash has a height');
      expect(
        tester.getSize(find.byKey(const Key('deeper-wash'))).height,
        TempoTokens.wash.deepHeight,
      );
    });

    withServer('moves up with the page as it scrolls', library, (
      tester,
      server,
    ) async {
      await open(tester, server, height: 500);
      final before = tester.getTopLeft(find.byKey(const Key('deeper-wash'))).dy;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -200));
      await tester.pump();
      final after = tester.getTopLeft(find.byKey(const Key('deeper-wash'))).dy;
      expect(after, lessThan(before));
    });
  });

  group('under the songs', () {
    withServer(
      'the artist card and More from the artist follow the songs',
      library,
      (tester, server) async {
        await open(tester, server, height: 1400);
        expect(find.byType(AlbumArtistSection), findsOneWidget);
        expect(find.byKey(const Key('album-artist-card')), findsOneWidget);
        expect(find.text('More from $rahman'), findsOneWidget);
        expect(
          tester.getTopLeft(find.byKey(const Key('album-artist-card'))).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(find.text('Adiye')).dy),
        );
      },
    );

    withServer(
      'an artist with no other album gets no card and no shelf',
      () => library(albums: [albumJson(kadal, 2012, 1)]),
      (tester, server) async {
        await open(tester, server, height: 1400);
        expect(find.byKey(const Key('album-artist-card')), findsNothing);
        expect(find.text('More from $rahman'), findsNothing);
      },
    );

    withServer(
      'the page ends with 48 px of space under the last thing',
      () => library(albums: [albumJson(kadal, 2012, 1)]),
      (tester, server) async {
        await open(tester, server, height: 1400);
        final scroll = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        expect(scroll.position.maxScrollExtent, 0, reason: 'it all fits here');
        final lastRow = find.ancestor(
          of: find.text('Adiye'),
          matching: find.byType(TrackRow),
        );
        final bottom = tester.getBottomLeft(lastRow).dy;
        final end = tester.getSize(find.byType(CustomScrollView)).height;
        expect(end - bottom, greaterThanOrEqualTo(48));
      },
    );
  });

  group('states', () {
    clientTestWidgets(
      'an album the server returns nothing for says there are no songs',
      (tester) async {
        setPhone(tester, dpr: 1, width: 390, height: 844);
        await tester.pumpWidget(
          host(const AlbumDetailView(album: kadal, artist: rahman, year: 2012)),
        );
        await settleScreen(tester);
        expect(find.text('No songs yet'), findsOneWidget);
        expect(find.byType(PillButton), findsNothing);
      },
      respond: routes({'/albums/tracks': <Object?>[]}),
    );

    clientTestWidgets(
      'a failing server shows the error with Retry',
      (tester) async {
        setPhone(tester, dpr: 1, width: 390, height: 844);
        await tester.pumpWidget(
          host(const AlbumDetailView(album: kadal, artist: rahman, year: 2012)),
        );
        await settleScreen(tester);
        expect(find.text('Could not load tracks'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);
      },
      respond: routes({'/albums/tracks': http.Response('server error', 500)}),
    );
  });

  group('tap targets and edges', () {
    withServer('everything you can press is at least 44 px', library, (
      tester,
      server,
    ) async {
      await open(tester, server, height: 1400);
      final targets = <String, Finder>{
        'back': find.byTooltip('Back'),
        'Play': find.widgetWithText(PillButton, 'Play'),
        'Shuffle': find.widgetWithText(PillButton, 'Shuffle'),
        'song row': find.byType(TrackRow).first,
        'artist card': find.byKey(const Key('album-artist-card')),
      };
      for (final e in targets.entries) {
        final size = tester.getSize(e.value);
        expect(size.height, greaterThanOrEqualTo(44), reason: e.key);
        expect(size.width, greaterThanOrEqualTo(44), reason: e.key);
      }
    });

    withServer(
      'nothing passes the right edge at 360 wide and 2x text',
      library,
      (tester, server) async {
        await open(tester, server, width: 360, textScale: 2, height: 2400);
        expect(tester.takeException(), isNull);
        for (final f in [
          find.text(kadal),
          find.widgetWithText(PillButton, 'Shuffle'),
          find.text('3:31'),
        ]) {
          expect(tester.getTopRight(f).dx, lessThanOrEqualTo(360));
        }
      },
    );
  });
}

/// A handler that remembers the shuffle switch instead of reaching the
/// platform player.
class _ShuffleHandler extends FakeHandler {
  bool shuffleOn = false;
  final List<bool> shuffleCalls = [];

  @override
  bool get shuffleEnabled => shuffleOn;

  @override
  Future<void> setShuffleEnabled(bool on) async {
    shuffleCalls.add(on);
    shuffleOn = on;
  }
}
