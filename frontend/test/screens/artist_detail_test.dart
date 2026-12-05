import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/artist_detail.dart';
import 'package:tempo/src/widgets/accent_scope.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/cover_cache.dart';
import 'package:tempo/src/widgets/state_view.dart';
import 'package:tempo/src/widgets/track_row.dart';
import 'package:http/http.dart' as http;

import '../support/screen_harness.dart';

/// S04 Artist: fanned covers, accent wash, title with a play button, songs.
class _Server {
  _Server({List<Map<String, dynamic>>? tracks}) : tracks = tracks ?? _three();

  List<Map<String, dynamic>> tracks;
  final List<Uri> requests = [];

  static List<Map<String, dynamic>> _three() => [
    trackJson(1, title: 'Opening', album: 'Alpha', accent: '#3FD6D3'),
    trackJson(2, title: 'Second', album: 'Alpha', accent: '#3FD6D3'),
    trackJson(3, title: 'Third', album: 'Beta', accent: '#FF7A64'),
    trackJson(4, title: 'Fourth', album: 'Gamma', accent: '#7B3FD6'),
    trackJson(5, title: 'Fifth', album: 'Gamma', accent: '#7B3FD6'),
  ];

  Future<http.Response> call(http.Request req) async {
    requests.add(req.url);
    if (req.url.path == '/artists/tracks') return jsonResponse(tracks);
    if (req.url.path == '/playlists') return jsonResponse([]);
    return http.Response('not found', 404);
  }
}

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
  String artist = 'Mira Sol',
  bool failingCovers = false,
}) async {
  setPhone(tester, textScale: textScale);
  Widget home = ArtistDetailView(artist: artist, trackCount: 5);
  if (failingCovers) {
    home = CoverImages(
      resolver: (url) => TestCovers.resolve('http://x/missing'),
      child: home,
    );
  }
  await tester.pumpWidget(host(home, handler: handler));
  await settleScreen(tester);
}

Color _fabFill(WidgetTester tester) => tester
    .widget<Material>(
      find
          .descendant(of: find.byType(PlayFab), matching: find.byType(Material))
          .first,
    )
    .color!;

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  group('layout', () {
    _screenTest('title, counts, play button and the songs', (
      tester,
      server,
    ) async {
      await _open(tester);
      expect(find.text('Mira Sol'), findsOneWidget);
      expect(find.text('3 albums · 5 songs'), findsOneWidget);
      expect(find.byType(PlayFab), findsOneWidget);
      expect(find.text('Songs'), findsOneWidget);
      expect(find.text('Opening'), findsOneWidget);
      // The album, as before, is the row subtitle.
      expect(find.text('Gamma'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    _screenTest('asks for the artist tracks by name, as before', (
      tester,
      server,
    ) async {
      await _open(tester, artist: 'Mira Sol & Co');
      final r = server.requests.firstWhere((u) => u.path == '/artists/tracks');
      expect(r.queryParameters['name'], 'Mira Sol & Co');
    });

    _screenTest('the artist name is the 40 sp display style', (
      tester,
      server,
    ) async {
      await _open(tester);
      final t = tester.widget<Text>(find.text('Mira Sol'));
      expect(t.style!.fontSize, 40);
      expect(t.style!.fontFamily, 'Space Grotesk');
    });

    _screenTest('a single album and song are singular', (tester, server) async {
      server.tracks = [trackJson(1, album: 'Only')];
      await _open(tester);
      expect(find.text('1 album · 1 song'), findsOneWidget);
    });

    _screenTest('song rows are 68 dp cover rows', (tester, server) async {
      await _open(tester);
      final row = find.widgetWithText(TrackRow, 'Opening');
      expect(tester.getSize(row).height, greaterThanOrEqualTo(68));
      final cover = find.descendant(of: row, matching: find.byType(TempoCover));
      expect(tester.getSize(cover).width, 52);
    });

    _screenTest('no blur and no filter anywhere', (tester, server) async {
      await _open(tester);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
    });

    _screenTest('back button returns', (tester, server) async {
      setPhone(tester);
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const ArtistDetailView(
                      artist: 'Mira Sol',
                      trackCount: 5,
                    ),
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
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Mira Sol'), findsOneWidget);
      final size = tester.getSize(find.byTooltip('Back'));
      expect(size.width, greaterThanOrEqualTo(TempoTokens.size.minTouch));
      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Mira Sol'), findsNothing);
    });
  });

  group('the fan of album covers', () {
    _screenTest('three albums give three tilted covers', (
      tester,
      server,
    ) async {
      await _open(tester);
      for (var i = 0; i < 3; i++) {
        expect(find.byKey(Key('fan-cover-$i')), findsOneWidget);
      }
      expect(find.byKey(const Key('fan-cover-3')), findsNothing);
      final tilted = tester
          .widgetList<Transform>(
            find.descendant(
              of: find.byKey(const Key('artist-fan')),
              matching: find.byType(Transform),
            ),
          )
          .where((t) => t.transform.storage[1] != 0)
          .length;
      expect(tilted, 2, reason: 'left and right are tilted, centre is level');
    });

    _screenTest('two albums give two covers, one album gives one', (
      tester,
      server,
    ) async {
      server.tracks = [
        trackJson(1, album: 'Alpha'),
        trackJson(2, album: 'Beta'),
      ];
      await _open(tester);
      expect(find.byKey(const Key('fan-cover-0')), findsOneWidget);
      expect(find.byKey(const Key('fan-cover-1')), findsOneWidget);
      expect(find.byKey(const Key('fan-cover-2')), findsNothing);
    });

    _screenTest('one album gives one level cover', (tester, server) async {
      server.tracks = [
        trackJson(1, album: 'Alpha'),
        trackJson(2, album: 'Alpha'),
      ];
      await _open(tester);
      expect(find.byKey(const Key('fan-cover-0')), findsOneWidget);
      expect(find.byKey(const Key('fan-cover-1')), findsNothing);
    });

    _screenTest('covers are 150 and 160 dp and decode at that size', (
      tester,
      server,
    ) async {
      await _open(tester);
      final sizes = [
        for (var i = 0; i < 3; i++)
          tester.getSize(find.byKey(Key('fan-cover-$i'))).width,
      ];
      expect(sizes.toSet(), {150.0, 160.0});
      final image =
          tester
                  .widget<Image>(
                    find
                        .descendant(
                          of: find.byKey(const Key('fan-cover-0')),
                          matching: find.byType(Image),
                        )
                        .first,
                  )
                  .image
              as ResizeImage;
      expect(image.width, coverDecodeWidth(sizes.first, 2));
      expect(image.allowUpscaling, isFalse);
    });

    _screenTest('covers that fail to load keep their accent tile', (
      tester,
      server,
    ) async {
      await _open(tester, failingCovers: true);
      expect(find.byKey(const Key('fan-cover-0')), findsOneWidget);
      expect(find.byKey(const Key('cover-placeholder')), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('accent', () {
    _screenTest('the page takes the colour of the artist cover', (
      tester,
      server,
    ) async {
      await _open(tester);
      expect(_fabFill(tester).toARGB32(), 0xFF3FD6D3);
      final washes = tester
          .widgetList<DecoratedBox>(find.byType(DecoratedBox))
          .map((d) => d.decoration)
          .whereType<BoxDecoration>()
          .map((d) => d.gradient)
          .whereType<LinearGradient>()
          .where((g) => g.colors.first.toARGB32() & 0xFFFFFF == 0x3FD6D3);
      expect(washes, isNotEmpty);
    });

    _screenTest('no accent from the server: the fallback colour', (
      tester,
      server,
    ) async {
      server.tracks = [trackJson(1), trackJson(2)];
      await _open(tester);
      expect(_fabFill(tester).toARGB32(), 0xFFFF5A36);
    });

    for (final grey in ['#808080', '#000000', '#FFFFFF', 'oops']) {
      _screenTest('a grey, black, white or broken accent ($grey) falls back', (
        tester,
        server,
      ) async {
        server.tracks = [trackJson(1, accent: grey), trackJson(2)];
        await _open(tester);
        expect(_fabFill(tester).toARGB32(), 0xFFFF5A36);
      });
    }

    _screenTest('a very bright yellow keeps dark text on the play button', (
      tester,
      server,
    ) async {
      server.tracks = [trackJson(1, accent: '#FFE600')];
      await _open(tester);
      expect(_fabFill(tester).toARGB32(), 0xFFFFE600);
      final icon = tester.widget<Icon>(
        find.descendant(of: find.byType(PlayFab), matching: find.byType(Icon)),
      );
      expect(icon.color, TempoTokens.colors.onAccentDark);
    });

    _screenTest('a dark cover colour is lightened to stay legible', (
      tester,
      server,
    ) async {
      server.tracks = [trackJson(1, accent: '#1B2A6B')];
      await _open(tester);
      expect(
        contrastRatio(_fabFill(tester), TempoTokens.colors.bg),
        greaterThanOrEqualTo(kMinAccentContrast),
      );
    });

    _screenTest('the page tint stays on the page, not the whole app', (
      tester,
      server,
    ) async {
      await _open(tester);
      // Above the page's own scope the app is still on the playing accent
      // (nothing is playing here, so the fallback).
      final app = Theme.of(tester.element(find.byType(NowPlayingAccentScope)));
      expect(
        (app.extension<TempoAccentTheme>()?.accent ?? resolveAccent(null)).color
            .toARGB32(),
        0xFFFF5A36,
      );
      expect(_fabFill(tester).toARGB32(), 0xFF3FD6D3);
    });
  });

  group('behaviour', () {
    _screenTest('the play button plays all, from the first song', (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      await _open(tester, handler: handler);
      await tester.tap(find.byType(PlayFab));
      expect(handler.loaded.single, hasLength(5));
      expect(handler.loadedIndex.single, 0);
    });

    _screenTest('tapping a song plays the list from that song', (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      await _open(tester, handler: handler);
      await tester.ensureVisible(find.text('Fourth'));
      await tester.tap(find.text('Fourth'));
      expect(handler.loaded.single, hasLength(5));
      expect(handler.loadedIndex.single, 3);
    });

    _screenTest('a long press offers to add the song to a playlist', (
      tester,
      server,
    ) async {
      await _open(tester);
      await tester.ensureVisible(find.text('Second'));
      await tester.longPress(find.text('Second'));
      await settleScreen(tester);
      expect(server.requests.map((u) => u.path), contains('/playlists'));
    });

    _screenTest('the song that is playing shows the bars', (
      tester,
      server,
    ) async {
      final handler = FakeHandler()..nowPlaying(track(3, title: 'Third'));
      await _open(tester, handler: handler);
      expect(
        find.descendant(
          of: find.widgetWithText(TrackRow, 'Third'),
          matching: find.byType(NowPlayingBars),
        ),
        findsOneWidget,
      );
    });
  });

  group('states', () {
    _screenTest('shows progress while loading', (tester, server) async {
      setPhone(tester);
      await tester.pumpWidget(
        host(const ArtistDetailView(artist: 'Mira Sol', trackCount: 5)),
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byTooltip('Back'), findsOneWidget);
      await settleScreen(tester);
    });

    _screenTest('an artist with no songs says so', (tester, server) async {
      server.tracks = [];
      await _open(tester);
      expect(find.byType(TempoStateView), findsOneWidget);
      expect(find.text('No songs yet'), findsOneWidget);
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(find.byKey(const Key('artist-fan')), findsNothing);
    });
  });

  group('long and international text at 360 dp', () {
    for (final scale in [1.0, 1.3]) {
      for (final name in [
        Edge.longArtist,
        Edge.arabic,
        Edge.hebrew,
        Edge.japanese,
        Edge.emoji,
        Edge.mixed,
      ]) {
        _screenTest('"${name.substring(0, 12)}" at ${scale}x', (
          tester,
          server,
        ) async {
          server.tracks = [
            trackJson(1, title: Edge.longTitle, album: name, accent: '#3FD6D3'),
            trackJson(2, title: name, album: Edge.longArtist),
            trackJson(3, title: Edge.emoji, album: Edge.arabic),
          ];
          await _open(tester, artist: name, textScale: scale);
          expect(tester.takeException(), isNull);
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, -500),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        });
      }
    }

    _screenTest('empty and loading do not overflow at 1.3x', (
      tester,
      server,
    ) async {
      server.tracks = [];
      await _open(tester, textScale: 1.3);
      expect(tester.takeException(), isNull);
    });
  });
}
