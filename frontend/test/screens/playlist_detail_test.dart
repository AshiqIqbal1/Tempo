import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/models/playlist.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/views/playlist_detail.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:frontend/src/widgets/cover.dart';
import 'package:frontend/src/widgets/state_view.dart';
import 'package:frontend/src/widgets/track_row.dart';
import 'package:frontend/src/widgets/wash.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/screen_harness.dart';

const _c = TempoTokens.colors;
const _t = TempoTokens.type;
const _z = TempoTokens.size;
const _r = TempoTokens.radius;
const _sp = TempoTokens.space;

const _roadTrip = PlaylistModel(id: 7, name: 'Road Trip', trackCount: 34);

/// The fake server: pages [all] by `limit` and `offset`, like the real one.
/// [override] replaces every answer (errors, delays).
class _Server {
  final log = <String>[];
  List<Map<String, dynamic>> all = manyTracks(34);
  Future<http.Response> Function(http.Request)? override;

  List<String> get tracksCalls =>
      log.where((l) => l.startsWith('GET /playlists/7/tracks')).toList();

  Future<http.Response> handle(http.Request req) async {
    log.add(
      '${req.method} ${req.url.path}${req.url.hasQuery ? '?${req.url.query}' : ''}',
    );
    final custom = override;
    if (custom != null) return custom(req);
    if (req.method == 'GET' && req.url.path == '/playlists/7/tracks') {
      final limit = int.parse(req.url.queryParameters['limit']!);
      final offset = int.parse(req.url.queryParameters['offset']!);
      return jsonResponse(all.skip(offset).take(limit).toList());
    }
    return http.Response('not found', 404);
  }
}

void _serverTest(
  String name,
  Future<void> Function(WidgetTester tester, _Server server) body,
) {
  testWidgets(name, (tester) {
    final server = _Server();
    return http.runWithClient(
      () => body(tester, server),
      () => MockClient(server.handle),
    );
  });
}

Widget _screen(
  FakeHandler handler, {
  PlaylistModel playlist = _roadTrip,
  Set<int> missingCovers = const {},
}) {
  return host(
    CoverImages(
      resolver: (url) {
        final missing = missingCovers.any((id) => url.contains('/tracks/$id/'));
        return TestCovers.resolve(missing ? 'http://x/missing' : url);
      },
      child: PlaylistDetailView(playlist: playlist),
    ),
    handler: handler,
  );
}

Future<void> _open(
  WidgetTester tester, {
  FakeHandler? handler,
  PlaylistModel playlist = _roadTrip,
  double scale = 1,
  Set<int> missingCovers = const {},
  bool settle = true,
}) async {
  setPhone(tester, textScale: scale);
  await tester.pumpWidget(
    _screen(
      handler ?? FakeHandler(),
      playlist: playlist,
      missingCovers: missingCovers,
    ),
  );
  await tester.pump();
  if (settle) await settleScreen(tester);
}

Future<void> _settleRoute(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

Finder _inRow(int index, Finder matching) =>
    find.descendant(of: find.byType(TrackRow).at(index), matching: matching);

LinearGradient _washGradient(WidgetTester tester) {
  final boxes = tester.widgetList<DecoratedBox>(
    find.descendant(
      of: find.byType(AccentWash),
      matching: find.byType(DecoratedBox),
    ),
  );
  return boxes
      .map((b) => b.decoration)
      .whereType<BoxDecoration>()
      .map((d) => d.gradient)
      .whereType<LinearGradient>()
      .single;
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

  group('layout and tokens', () {
    _serverTest(
      'a 210 dp mosaic of the first four covers, centred, hero radius, shadow',
      (tester, server) async {
        await _open(tester);
        final mosaic = tester.widget<TempoMosaic>(find.byType(TempoMosaic));
        expect(mosaic.size, _z.mosaicLarge);
        expect(mosaic.radius, _r.heroAll);
        expect(mosaic.urls, [
          for (var i = 1; i <= 4; i++) '$testServer/tracks/$i/art/thumbnail',
        ]);
        expect(
          tester.getSize(find.byType(TempoMosaic)),
          Size.square(_z.mosaicLarge),
        );
        expect(tester.getCenter(find.byType(TempoMosaic)).dx, 360 / 2);
        // Below the 56 dp back row, 8 dp apart.
        expect(
          tester.getTopLeft(find.byType(TempoMosaic)).dy,
          _z.appBarHeight + _sp.xs,
        );
        expect(
          find.descendant(
            of: find.byType(TempoMosaic),
            matching: find.byType(TempoCover),
          ),
          findsNWidgets(4),
        );
        final frame = tester.widget<DecoratedBox>(
          find.byKey(const Key('playlist-mosaic-frame')),
        );
        final deco = frame.decoration as BoxDecoration;
        expect(deco.boxShadow, TempoTokens.shadow.coverLarge);
        expect(deco.borderRadius, _r.heroAll);
      },
    );

    _serverTest('an accent wash sits behind the header, never an image', (
      tester,
      server,
    ) async {
      await _open(tester);
      expect(find.byType(AccentWash), findsOneWidget);
      final g = _washGradient(tester);
      expect(g.colors.first.toARGB32() & 0xFFFFFF, 0xFF5A36);
      expect(g.colors.first.a, closeTo(TempoTokens.wash.medium, 0.01));
      expect(g.colors.last.a, 0);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
    });

    _serverTest('the wash follows the accent of the playing song', (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      await _open(tester, handler: handler);
      handler.nowPlaying(track(1, accent: '#3FD6D3'));
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(seconds: 1));
      expect(
        _washGradient(tester).colors.first.toARGB32() & 0xFFFFFF,
        0x3FD6D3,
      );
    });

    _serverTest('title, track count and a 56 dp play button at the end', (
      tester,
      server,
    ) async {
      await _open(tester);
      final title = tester.widget<Text>(find.text('Road Trip'));
      expect(title.style!.fontSize, _t.titleLarge.fontSize);
      expect(title.style!.fontFamily, 'Space Grotesk');
      expect(title.style!.color, _c.text);
      expect(title.maxLines, 2);
      expect(title.overflow, TextOverflow.ellipsis);
      final sub = tester.widget<Text>(find.text('34 tracks'));
      expect(sub.style!.fontSize, _t.bodySmall.fontSize);
      expect(sub.style!.color, _c.textSecondary);

      expect(tester.getSize(find.byType(PlayFab)), Size.square(_z.fab));
      expect(tester.getTopRight(find.byType(PlayFab)).dx, 360 - _z.gutter);
      // The play button is centred on the title block.
      final block =
          tester.getTopLeft(find.text('Road Trip')).dy +
          (tester.getBottomLeft(find.text('34 tracks')).dy -
                  tester.getTopLeft(find.text('Road Trip')).dy) /
              2;
      expect(tester.getCenter(find.byType(PlayFab)).dy, closeTo(block, 0.5));
      // 16 dp below the mosaic.
      expect(
        tester.getTopLeft(find.byType(PlayFab)).dy,
        tester.getBottomLeft(find.byType(TempoMosaic)).dy + _sp.md,
      );
    });

    _serverTest('songs are cover rows with each track accent', (
      tester,
      server,
    ) async {
      await _open(tester);
      final rows = tester.widgetList<TrackRow>(find.byType(TrackRow)).toList();
      expect(rows, isNotEmpty);
      expect(rows[0].title, 'Track 1');
      expect(rows[0].subtitle, 'Artist');
      expect(rows[0].number, isNull);
      expect(rows[0].coverUrl, '$testServer/tracks/1/art/thumbnail');
      expect(rows[0].coverAccent, '#FF7A64');
      expect(rows[1].coverAccent, '#3FD6D3');
      expect(
        tester
            .getSize(
              find.descendant(
                of: find.byType(TrackRow).first,
                matching: find.byType(TempoCover),
              ),
            )
            .width,
        _z.rowCover,
      );
      expect(
        tester.getSize(find.byType(TrackRow).first).height,
        greaterThanOrEqualTo(_z.rowHeight),
      );
      // The list starts 8 dp under the title row.
      expect(
        tester.getTopLeft(find.byType(TrackRow).first).dy,
        tester.getBottomLeft(find.byType(PlayFab)).dy + _sp.xs,
      );
    });

    _serverTest('touch targets and labels: back, play and rows', (
      tester,
      server,
    ) async {
      final handle = tester.ensureSemantics();
      await _open(tester);
      final back = tester.getSize(find.byTooltip('Back'));
      expect(back.width, greaterThanOrEqualTo(_z.minTouch));
      expect(back.height, greaterThanOrEqualTo(_z.minTouch));
      expect(find.bySemanticsLabel('Play all'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Track 1, Artist')), findsOneWidget);
      handle.dispose();
    });
  });

  group('behaviour is unchanged', () {
    _serverTest('the first page is 20 tracks from offset 0', (
      tester,
      server,
    ) async {
      await _open(tester);
      expect(server.log, ['GET /playlists/7/tracks?limit=20&offset=0']);
    });

    _serverTest('the play button queues the whole playlist, from the start', (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      await _open(tester, handler: handler);
      await tester.tap(find.byType(PlayFab));
      await settleScreen(tester);
      expect(handler.loaded.length, 1);
      expect(handler.loaded.single.map((t) => t.id), [
        for (var i = 1; i <= 34; i++) i,
      ]);
      expect(handler.loadedIndex.single, 0);
    });

    _serverTest('tapping a row plays the list from that row', (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      await _open(tester, handler: handler);
      await tester.tap(find.byType(TrackRow).at(2));
      await settleScreen(tester);
      expect(handler.loaded.single.length, 34);
      expect(handler.loadedIndex.single, 2);
    });

    _serverTest('the playing song shows the bars and an accent title', (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      await _open(tester, handler: handler);
      expect(find.byType(NowPlayingBars), findsNothing);
      handler.nowPlaying(track(3));
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(NowPlayingBars), findsOneWidget);
      expect(_inRow(2, find.byType(NowPlayingBars)), findsOneWidget);
      final style = tester.widget<Text>(_inRow(2, find.text('Track 3'))).style!;
      expect(style.color, _c.fallbackAccent);
    });

    _serverTest('scrolling to the end loads the next page, then stops', (
      tester,
      server,
    ) async {
      server.all = manyTracks(25);
      await _open(tester);
      expect(server.tracksCalls.length, 1);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -6000));
      await tester.pump();
      await settleScreen(tester);
      expect(server.tracksCalls, [
        'GET /playlists/7/tracks?limit=20&offset=0',
        'GET /playlists/7/tracks?limit=20&offset=20',
      ]);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -6000));
      await tester.pump();
      await settleScreen(tester);
      expect(find.text('Track 25'), findsOneWidget);
      // 25 is fewer than a full page, so that was the last one.
      expect(server.tracksCalls.length, 2);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    _serverTest('a spinner ends the list while the next page loads', (
      tester,
      server,
    ) async {
      final next = Completer<http.Response>();
      final everything = manyTracks(34);
      server.override = (req) {
        if (req.url.queryParameters['offset'] == '20') return next.future;
        return Future.value(jsonResponse(everything.take(20).toList()));
      };
      await _open(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -6000));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(server.tracksCalls.length, 2);

      next.complete(jsonResponse(everything.skip(20).toList()));
      await settleScreen(tester);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -6000));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Track 34'), findsOneWidget);
    });

    testWidgets('the back button goes back to the previous screen', (
      tester,
    ) async {
      final server = _Server();
      await http.runWithClient(() async {
        setPhone(tester);
        await tester.pumpWidget(
          host(
            Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            const PlaylistDetailView(playlist: _roadTrip),
                      ),
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await _settleRoute(tester);
        await settleScreen(tester);
        expect(find.byType(PlaylistDetailView), findsOneWidget);
        await tester.tap(find.byTooltip('Back'));
        await _settleRoute(tester);
        expect(find.byType(PlaylistDetailView), findsNothing);
        expect(find.text('open'), findsOneWidget);
      }, () => MockClient(server.handle));
    });
  });

  group('empty, error and loading states', () {
    _serverTest('an empty playlist: a state view, title and back, no play', (
      tester,
      server,
    ) async {
      server.all = [];
      await _open(tester);
      expect(find.byType(TempoStateView), findsOneWidget);
      expect(find.text('No tracks yet'), findsOneWidget);
      expect(find.text('Road Trip'), findsOneWidget);
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(find.byType(PlayFab), findsNothing);
      expect(find.byType(TrackRow), findsNothing);
      expect(find.byType(TempoMosaic), findsNothing);
    });

    _serverTest('a server error shows a retry that asks for page one again', (
      tester,
      server,
    ) async {
      server.override = (_) async => jsonResponse({'error': 'boom'}, 500);
      await _open(tester);
      expect(find.byType(TempoStateView), findsOneWidget);
      expect(find.text("Can't load this playlist"), findsOneWidget);
      expect(find.text('No tracks yet'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(PlayFab), findsNothing);
      expect(find.text('Road Trip'), findsOneWidget);

      server.override = null;
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await settleScreen(tester);
      expect(server.tracksCalls, [
        'GET /playlists/7/tracks?limit=20&offset=0',
        'GET /playlists/7/tracks?limit=20&offset=0',
      ]);
      expect(find.byType(TempoStateView), findsNothing);
      expect(find.byType(TrackRow), findsWidgets);
      expect(find.byType(PlayFab), findsOneWidget);
    });

    _serverTest('an unreachable server shows the same retry', (
      tester,
      server,
    ) async {
      server.override = (_) async => throw http.ClientException('refused');
      await _open(tester);
      expect(find.text("Can't load this playlist"), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    _serverTest('while loading: the title and a spinner, no play button', (
      tester,
      server,
    ) async {
      final reply = Completer<http.Response>();
      server.override = (_) => reply.future;
      await _open(tester);
      expect(find.text('Road Trip'), findsOneWidget);
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(TempoStateView), findsNothing);
      expect(find.byType(PlayFab), findsNothing);

      reply.complete(jsonResponse(manyTracks(3)));
      await settleScreen(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(TrackRow), findsNWidgets(3));
      expect(find.byType(PlayFab), findsOneWidget);
    });

    _serverTest('a playlist of fewer than four songs leaves empty tiles', (
      tester,
      server,
    ) async {
      server.all = manyTracks(2);
      await _open(tester);
      expect(
        find.descendant(
          of: find.byType(TempoMosaic),
          matching: find.byIcon(Icons.music_note_rounded),
        ),
        findsNWidgets(2),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('long text, other scripts, missing art', () {
    final odd = <String>[
      Edge.longTitle,
      Edge.arabic,
      Edge.hebrew,
      Edge.japanese,
      Edge.emoji,
      Edge.mixed,
    ];

    for (final scale in [1.0, 1.3]) {
      _serverTest('a very long playlist name wraps then is cut at ${scale}x', (
        tester,
        server,
      ) async {
        await _open(
          tester,
          scale: scale,
          playlist: PlaylistModel(
            id: 7,
            name: Edge.longTitle,
            trackCount: 1234567,
          ),
        );
        expect(tester.takeException(), isNull);
        final title = tester.widget<Text>(find.text(Edge.longTitle));
        expect(title.maxLines, 2);
        expect(title.overflow, TextOverflow.ellipsis);
        expect(find.byType(PlayFab), findsOneWidget);
        // The play button keeps its place at the end of the row.
        expect(tester.getTopRight(find.byType(PlayFab)).dx, 360 - _z.gutter);
      });

      for (final name in [
        Edge.arabic,
        Edge.hebrew,
        Edge.japanese,
        Edge.emoji,
      ]) {
        _serverTest('the name "$name" lays out at ${scale}x', (
          tester,
          server,
        ) async {
          await _open(
            tester,
            scale: scale,
            playlist: PlaylistModel(id: 7, name: name, trackCount: 3),
          );
          expect(tester.takeException(), isNull);
          expect(find.text(name), findsOneWidget);
        });
      }

      _serverTest('long, RTL, CJK and emoji songs fit at ${scale}x', (
        tester,
        server,
      ) async {
        server.all = [
          for (var i = 0; i < odd.length; i++)
            trackJson(
              i + 1,
              title: odd[i],
              artist: odd[(i + 1) % odd.length],
              accent: '#3FD6D3',
            ),
        ];
        await _open(tester, scale: scale);
        expect(tester.takeException(), isNull);
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
        await tester.pump();
        expect(tester.takeException(), isNull);
        final title = tester.widget<Text>(find.text(Edge.longTitle).first);
        expect(title.maxLines, 1);
        expect(title.overflow, TextOverflow.ellipsis);
      });

      _serverTest('the empty and error states fit at ${scale}x', (
        tester,
        server,
      ) async {
        server.all = [];
        await _open(
          tester,
          scale: scale,
          playlist: PlaylistModel(id: 7, name: Edge.longTitle, trackCount: 0),
        );
        expect(find.text('No tracks yet'), findsOneWidget);
        expect(tester.takeException(), isNull);
        server.override = (_) async => jsonResponse({}, 500);
        await tester.pumpWidget(const SizedBox());
        await _open(
          tester,
          scale: scale,
          playlist: PlaylistModel(id: 7, name: Edge.arabic, trackCount: 0),
        );
        expect(find.text("Can't load this playlist"), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    _serverTest(
      'missing covers keep their accent tiles in the mosaic and rows',
      (tester, server) async {
        await _open(tester, missingCovers: {1, 2});
        await TestCovers.settle(tester);
        expect(tester.takeException(), isNull);
        expect(
          find.descendant(
            of: find.byType(TempoMosaic),
            matching: find.byIcon(Icons.music_note_rounded),
          ),
          findsNWidgets(2),
        );
        expect(
          _inRow(0, find.byIcon(Icons.music_note_rounded)),
          findsOneWidget,
        );
        expect(_inRow(2, find.byIcon(Icons.music_note_rounded)), findsNothing);
        expect(find.text('Track 1'), findsOneWidget);
      },
    );

    _serverTest('a short, zoomed screen scrolls instead of overflowing', (
      tester,
      server,
    ) async {
      setPhone(tester, height: 420, textScale: 2);
      await tester.pumpWidget(_screen(FakeHandler()));
      await tester.pump();
      await settleScreen(tester);
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -700));
      await tester.pump();
      expect(tester.takeException(), isNull);

      server.all = [];
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_screen(FakeHandler()));
      await tester.pump();
      await settleScreen(tester);
      expect(tester.takeException(), isNull);
    });
  });
}
