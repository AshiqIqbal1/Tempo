import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/search.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/state_view.dart';
import 'package:tempo/src/widgets/top_result_card.dart';
import 'package:tempo/src/widgets/track_row.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/screen_harness.dart';

const _c = TempoTokens.colors;
const _t = TempoTokens.type;
const _z = TempoTokens.size;
const _r = TempoTokens.radius;

/// The fake server: records every request, answers with [reply].
class _Server {
  final log = <Uri>[];
  Future<http.Response> Function(http.Request) reply = (_) async =>
      http.Response('not found', 404);

  void json(Object? body, [int status = 200]) =>
      reply = (_) async => jsonResponse(body, status);
}

void _serverTest(
  String name,
  Future<void> Function(WidgetTester tester, _Server server) body,
) {
  testWidgets(name, (tester) {
    final server = _Server();
    return http.runWithClient(
      () => body(tester, server),
      () => MockClient((req) {
        server.log.add(req.url);
        return server.reply(req);
      }),
    );
  });
}

/// The assistant, switched on or off without asking a server.
class _Assistant extends AssistantAvailabilityNotifier {
  _Assistant(this.on);

  final bool on;

  @override
  AssistantAvailability build() =>
      AssistantAvailability(visible: on, loaded: true);
}

/// The screen where the home screen puts it. Tracks in [missingCovers] have
/// art that fails to load.
Widget _screen(
  FakeHandler handler, {
  Set<int> missingCovers = const {},
  bool assistant = false,
  VoidCallback? onAsk,
  List<Override> overrides = const [],
}) {
  return host(
    CoverImages(
      resolver: (url) {
        final missing = missingCovers.any((id) => url.contains('/tracks/$id/'));
        return TestCovers.resolve(missing ? 'http://x/missing' : url);
      },
      child: Scaffold(body: SearchView(onAsk: onAsk)),
    ),
    handler: handler,
    overrides: [
      assistantAvailabilityProvider.overrideWith(() => _Assistant(assistant)),
      ...overrides,
    ],
  );
}

Future<void> _open(
  WidgetTester tester, {
  FakeHandler? handler,
  double scale = 1,
  Set<int> missingCovers = const {},
  bool assistant = false,
  VoidCallback? onAsk,
  List<Override> overrides = const [],
}) async {
  setPhone(tester, textScale: scale);
  await tester.pumpWidget(
    _screen(
      handler ?? FakeHandler(),
      missingCovers: missingCovers,
      assistant: assistant,
      onAsk: onAsk,
      overrides: overrides,
    ),
  );
  await tester.pump();
}

Future<void> _type(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField), query);
  await tester.pump(const Duration(milliseconds: 200));
  await settleScreen(tester);
}

Finder _inRow(int index, Finder matching) =>
    find.descendant(of: find.byType(TrackRow).at(index), matching: matching);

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
    _serverTest('a big title, then a 56 dp pill field in the inverse colours', (
      tester,
      server,
    ) async {
      await _open(tester);

      final title = tester.widget<Text>(find.text('Search'));
      expect(title.style!.fontSize, _t.displayLarge.fontSize);
      expect(title.style!.fontFamily, 'Space Grotesk');
      expect(title.style!.color, _c.text);

      final field = tester.widget<TextField>(find.byType(TextField));
      final deco = field.decoration!;
      expect(deco.filled, isTrue);
      expect(deco.fillColor, _c.inverseSurface);
      expect(field.style!.color, _c.onInverseSurface);
      expect(field.style!.fontSize, _t.body.fontSize);
      expect(deco.hintStyle!.color, _c.textTertiary);
      final border = deco.border! as OutlineInputBorder;
      expect(border.borderRadius, _r.pillAll);
      expect(border.borderSide, BorderSide.none);
      expect(tester.getSize(find.byType(TextField)).height, _z.fieldHeight);
      expect(tester.getTopLeft(find.byType(TextField)).dx, _z.gutter);
      expect(tester.getTopRight(find.byType(TextField)).dx, 360 - _z.gutter);

      final icon = tester.widget<Icon>(find.byIcon(Icons.search_rounded).first);
      expect(icon.color, _c.onInverseSurface);
    });

    _serverTest('rows of one album share the cover url the server named', (
      tester,
      server,
    ) async {
      final hash = 'ab12cd34' * 8;
      server.json([
        for (final id in [1, 2, 3]) {...trackJson(id), 'art_hash': hash},
        trackJson(4),
      ]);
      await _open(tester);
      await _type(tester, 'night');

      final named = '$testServer/api/v1/art/$hash?size=thumb';
      // The first song is the Top result card, the rest are rows.
      expect(
        tester.widget<TopResultCard>(find.byType(TopResultCard)).coverUrl,
        named,
      );
      final rows = tester.widgetList<TrackRow>(find.byType(TrackRow)).toList();
      expect([for (final r in rows.take(2)) r.coverUrl], [named, named]);
      // A track the server gave no hash keeps the per-track route.
      expect(rows[2].coverUrl, '$testServer/tracks/4/art/thumbnail');
    });

    _serverTest('the first song is a Top result card, the rest are rows', (
      tester,
      server,
    ) async {
      server.json(manyTracks(4));
      await _open(tester);
      await _type(tester, 'night');

      final top = tester.widget<TopResultCard>(find.byType(TopResultCard));
      expect(top.title, 'Track 1');
      expect(top.subtitle, 'Artist · Album');
      expect(top.coverUrl, '$testServer/tracks/1/art/thumbnail');
      expect(top.coverAccent, '#FF7A64');

      final rows = tester.widgetList<TrackRow>(find.byType(TrackRow)).toList();
      expect(rows.length, 3);
      expect(rows[0].title, 'Track 2');
      expect(rows[0].subtitle, 'Artist · Album');
      expect(rows[0].number, isNull);
      expect(rows[0].coverUrl, '$testServer/tracks/2/art/thumbnail');
      // The track's own accent goes to its cover tile.
      expect(rows[0].coverAccent, '#3FD6D3');
      expect(
        tester.getSize(find.byType(TempoCover).at(1)),
        Size.square(_z.rowCover),
      );
      expect(
        tester.getSize(find.byType(TrackRow).first).height,
        greaterThanOrEqualTo(_z.rowHeight),
      );
      final style = tester.widget<Text>(find.text('Track 2').first).style!;
      expect(style.fontSize, _t.titleSmall.fontSize);
      expect(style.color, _c.text);
      expect(tester.takeException(), isNull);
    });

    _serverTest('Top result and Songs are titled sections, in that order', (
      tester,
      server,
    ) async {
      server.json(manyTracks(4));
      await _open(tester);
      await _type(tester, 'night');
      final top = tester.getTopLeft(find.text('Top result')).dy;
      final card = tester.getTopLeft(find.byType(TopResultCard)).dy;
      final songs = tester.getTopLeft(find.text('Songs')).dy;
      final row = tester.getTopLeft(find.byType(TrackRow).first).dy;
      expect(top, lessThan(card));
      expect(card, lessThan(songs));
      expect(songs, lessThan(row));
    });

    _serverTest('one match is just the Top result, with no Songs title', (
      tester,
      server,
    ) async {
      server.json(manyTracks(1));
      await _open(tester);
      await _type(tester, 'night');
      expect(find.byType(TopResultCard), findsOneWidget);
      expect(find.text('Top result'), findsOneWidget);
      expect(find.text('Songs'), findsNothing);
      expect(find.byType(TrackRow), findsNothing);
    });

    _serverTest('no blur or image filter anywhere, with or without results', (
      tester,
      server,
    ) async {
      server.json(manyTracks(4));
      await _open(tester);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
      await _type(tester, 'night');
      expect(find.byType(TrackRow), findsWidgets);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
    });

    _serverTest('every row and the clear button are at least 48 dp to touch', (
      tester,
      server,
    ) async {
      server.json(manyTracks(4));
      await _open(tester);
      await _type(tester, 'night');
      final clear = tester.getSize(find.byTooltip('Clear'));
      expect(clear.width, greaterThanOrEqualTo(_z.minTouch));
      expect(clear.height, greaterThanOrEqualTo(_z.minTouch));
      for (var i = 0; i < 3; i++) {
        expect(
          tester.getSize(find.byType(TrackRow).at(i)).height,
          greaterThanOrEqualTo(_z.minTouch),
        );
      }
      final card = tester.getSize(find.byType(TopResultCard));
      expect(card.height, greaterThanOrEqualTo(_z.minTouch));
    });

    _serverTest('a row is one semantic button with its title and artist', (
      tester,
      server,
    ) async {
      final handle = tester.ensureSemantics();
      server.json(manyTracks(4));
      await _open(tester);
      await _type(tester, 'night');
      expect(find.bySemanticsLabel(RegExp('Track 1, Artist')), findsOneWidget);
      handle.dispose();
    });
  });

  group('behaviour is unchanged', () {
    _serverTest('typing asks the server for 30 songs, after a 150 ms pause', (
      tester,
      server,
    ) async {
      server.json(manyTracks(4));
      await _open(tester);
      await tester.enterText(find.byType(TextField), 'night');
      await tester.pump(const Duration(milliseconds: 100));
      expect(server.log, isEmpty);
      await tester.pump(const Duration(milliseconds: 100));
      await settleScreen(tester);
      expect(server.log.length, 1);
      expect(server.log.single.path, '/tracks/search');
      expect(server.log.single.queryParameters, {'q': 'night', 'limit': '30'});
    });

    _serverTest('fast typing sends only the last query', (
      tester,
      server,
    ) async {
      server.json(manyTracks(3));
      await _open(tester);
      for (final q in ['n', 'ni', 'nig', 'nigh']) {
        await tester.enterText(find.byType(TextField), q);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump(const Duration(milliseconds: 200));
      await settleScreen(tester);
      expect(server.log.length, 1);
      expect(server.log.single.queryParameters['q'], 'nigh');
    });

    _serverTest('the query is url-encoded, including right-to-left text', (
      tester,
      server,
    ) async {
      server.json(manyTracks(2));
      await _open(tester);
      await _type(tester, 'rock & roll ${Edge.arabic}');
      expect(
        server.log.single.queryParameters['q'],
        'rock & roll ${Edge.arabic}',
      );
    });

    _serverTest('tapping a result loads the whole result list at that song', (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      server.json(manyTracks(4));
      await _open(tester, handler: handler);
      await _type(tester, 'night');
      // The second row is the third song.
      await tester.tap(find.byType(TrackRow).at(1));
      await tester.pump();
      expect(handler.loaded.length, 1);
      expect(handler.loaded.single.map((t) => t.id), [1, 2, 3, 4]);
      expect(handler.loadedIndex.single, 2);
    });

    _serverTest(
      'the Top result card and its play button start the first song',
      (tester, server) async {
        final handler = FakeHandler();
        server.json(manyTracks(4));
        await _open(tester, handler: handler);
        await _type(tester, 'night');
        await tester.tap(find.byKey(const Key('top-result')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('top-result-play')));
        await tester.pump();
        expect(handler.loaded.length, 2);
        expect(handler.loaded.last.map((t) => t.id), [1, 2, 3, 4]);
        expect(handler.loadedIndex, [0, 0]);
      },
    );

    _serverTest('the playing song shows the bars and an accent title', (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      server.json(manyTracks(4));
      await _open(tester, handler: handler);
      await _type(tester, 'night');
      expect(find.byType(NowPlayingBars), findsNothing);

      handler.nowPlaying(track(2));
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(NowPlayingBars), findsOneWidget);
      expect(_inRow(0, find.byType(NowPlayingBars)), findsOneWidget);
      final style = tester.widget<Text>(_inRow(0, find.text('Track 2'))).style!;
      expect(style.color, _c.fallbackAccent);
      expect(_inRow(1, find.byType(NowPlayingBars)), findsNothing);

      // The Top result card marks it too, when it is the song playing.
      handler.nowPlaying(track(1));
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.descendant(
          of: find.byType(TopResultCard),
          matching: find.byType(NowPlayingBars),
        ),
        findsOneWidget,
      );
    });

    _serverTest(
      'the clear button empties the field and goes back to the start',
      (tester, server) async {
        server.json(manyTracks(4));
        await _open(tester);
        await _type(tester, 'night');
        expect(find.byType(TrackRow), findsWidgets);
        final before = server.log.length;
        await tester.tap(find.byTooltip('Clear'));
        await tester.pump();
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.controller!.text, '');
        expect(find.byType(TrackRow), findsNothing);
        expect(find.text('Search your library'), findsOneWidget);
        expect(find.byTooltip('Clear'), findsNothing);
        expect(server.log.length, before);
      },
    );
  });

  group('empty, error and loading states', () {
    _serverTest('before anything is typed: a state view, and no request', (
      tester,
      server,
    ) async {
      await _open(tester);
      expect(find.byType(TempoStateView), findsOneWidget);
      expect(find.text('Search your library'), findsOneWidget);
      expect(find.byType(TrackRow), findsNothing);
      expect(server.log, isEmpty);
    });

    _serverTest('a search with no matches says so and names the query', (
      tester,
      server,
    ) async {
      server.json(<Object>[]);
      await _open(tester);
      await _type(tester, 'zzzz');
      expect(find.text('No results'), findsOneWidget);
      expect(
        find.text('Nothing in your library matches "zzzz".'),
        findsOneWidget,
      );
      expect(find.byType(TrackRow), findsNothing);
      expect(find.byType(TopResultCard), findsNothing);
      expect(tester.takeException(), isNull);
    });

    _serverTest(
      'results for older text are hidden while the next query waits',
      (tester, server) async {
        server.json(manyTracks(3));
        await _open(tester);
        await _type(tester, 'night');
        expect(find.byType(TopResultCard), findsOneWidget);
        expect(find.byType(TrackRow), findsNWidgets(2));
        await tester.enterText(find.byType(TextField), 'nights');
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(TrackRow), findsNothing);
        expect(find.byType(TopResultCard), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(server.log.length, 1);
      },
    );

    _serverTest('a server error shows a retry that repeats the search', (
      tester,
      server,
    ) async {
      server.json({'error': 'boom'}, 500);
      await _open(tester);
      await _type(tester, 'night');
      expect(find.byType(TempoStateView), findsOneWidget);
      expect(find.text("Can't search right now"), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('No results'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      server.json(manyTracks(3));
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await settleScreen(tester);
      expect(server.log.length, 2);
      expect(server.log.last.queryParameters, {'q': 'night', 'limit': '30'});
      expect(find.byType(TempoStateView), findsNothing);
      expect(find.byType(TopResultCard), findsOneWidget);
      expect(find.byType(TrackRow), findsNWidgets(2));
    });

    _serverTest('an unreachable server shows the same retry', (
      tester,
      server,
    ) async {
      server.reply = (_) async => throw http.ClientException('refused');
      await _open(tester);
      await _type(tester, 'night');
      expect(find.text("Can't search right now"), findsOneWidget);
      server.json(manyTracks(2));
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await settleScreen(tester);
      expect(find.byType(TopResultCard), findsOneWidget);
      expect(find.byType(TrackRow), findsOneWidget);
    });

    _serverTest('a new query clears the error', (tester, server) async {
      server.json({}, 503);
      await _open(tester);
      await _type(tester, 'night');
      expect(find.text("Can't search right now"), findsOneWidget);
      server.json(manyTracks(2));
      await _type(tester, 'nights');
      expect(find.text("Can't search right now"), findsNothing);
      expect(find.byType(TopResultCard), findsOneWidget);
      expect(find.byType(TrackRow), findsOneWidget);
    });

    _serverTest('while the server thinks: a spinner, then the results', (
      tester,
      server,
    ) async {
      final reply = Completer<http.Response>();
      server.reply = (_) => reply.future;
      await _open(tester);
      // Waiting out the typing pause already counts as busy.
      await tester.enterText(find.byType(TextField), 'night');
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('No results'), findsNothing);
      expect(server.log, isEmpty);

      await tester.pump(const Duration(milliseconds: 200));
      await settleScreen(tester);
      expect(server.log.length, 1);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(TempoStateView), findsNothing);
      // The field stays usable.
      expect(find.byType(TextField), findsOneWidget);

      reply.complete(jsonResponse(manyTracks(3)));
      await settleScreen(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(TopResultCard), findsOneWidget);
      expect(find.byType(TrackRow), findsNWidgets(2));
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
      _serverTest('long, RTL, CJK and emoji rows fit at ${scale}x text', (
        tester,
        server,
      ) async {
        server.json([
          for (var i = 0; i < odd.length; i++)
            trackJson(
              i + 1,
              title: odd[i],
              artist: odd[(i + 1) % odd.length],
              album: odd[(i + 2) % odd.length],
              accent: '#3FD6D3',
            ),
        ]);
        await _open(tester, scale: scale);
        await _type(tester, Edge.japanese);
        expect(tester.takeException(), isNull);
        final rows = tester.widgetList<TrackRow>(find.byType(TrackRow));
        expect(rows, isNotEmpty);
        for (final row in rows) {
          expect(odd, contains(row.title));
        }
        final title = tester.widget<Text>(find.text(Edge.longTitle).first);
        expect(title.maxLines, 1);
        expect(title.overflow, TextOverflow.ellipsis);
        await tester.drag(find.byType(ListView), const Offset(0, -600));
        await tester.pump();
        expect(tester.takeException(), isNull);
      });

      _serverTest('the empty, error and no-result states fit at ${scale}x', (
        tester,
        server,
      ) async {
        await _open(tester, scale: scale);
        expect(tester.takeException(), isNull);
        server.json(<Object>[]);
        await _type(tester, '${Edge.longTitle} ${Edge.arabic}');
        expect(find.text('No results'), findsOneWidget);
        expect(tester.takeException(), isNull);
        server.json({}, 500);
        await _type(tester, '${Edge.emoji} ${Edge.hebrew}');
        expect(find.text("Can't search right now"), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    _serverTest('a short, zoomed screen scrolls the state view', (
      tester,
      server,
    ) async {
      setPhone(tester, height: 420, textScale: 2);
      await tester.pumpWidget(_screen(FakeHandler()));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    _serverTest('works without a surrounding scaffold too', (
      tester,
      server,
    ) async {
      server.json(manyTracks(2));
      setPhone(tester);
      await tester.pumpWidget(host(const SearchView()));
      await tester.pump();
      await _type(tester, 'night');
      expect(find.byType(TopResultCard), findsOneWidget);
      expect(find.byType(TrackRow), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    _serverTest('a missing cover keeps its accent tile and a note icon', (
      tester,
      server,
    ) async {
      server.json(manyTracks(3));
      await _open(tester, missingCovers: {1, 2});
      await _type(tester, 'night');
      await TestCovers.settle(tester);
      expect(tester.takeException(), isNull);
      // Track 1 is the Top result card, tracks 2 and 3 are the rows.
      expect(
        find.descendant(
          of: find.byType(TopResultCard),
          matching: find.byIcon(Icons.music_note_rounded),
        ),
        findsOneWidget,
      );
      expect(_inRow(0, find.byIcon(Icons.music_note_rounded)), findsOneWidget);
      expect(_inRow(1, find.byIcon(Icons.music_note_rounded)), findsNothing);
      expect(
        _inRow(0, find.byKey(const Key('cover-placeholder'))),
        findsOneWidget,
      );
      // The rest of the row is unaffected.
      expect(find.text('Track 1'), findsOneWidget);
    });
  });
}
