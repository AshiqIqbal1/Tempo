import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/add_to_playlist.dart';
import 'package:frontend/src/widgets/sheet_handle.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/screen_harness.dart';

const _c = TempoColors();
const _t = TempoTokens.type;
const _z = TempoTokens.size;
const _r = TempoTokens.radius;
const _sp = TempoTokens.space;

Map<String, dynamic> _pl(int id, String name, int count) => {
  'id': id,
  'name': name,
  'track_count': count,
};

class _Server {
  final log = <String>[];
  final bodies = <String, String>{};
  List<Map<String, dynamic>> playlists = [
    _pl(1, 'Gym', 12),
    _pl(2, 'Late Night Focus', 18),
    _pl(3, 'Road Trip', 1),
  ];
  Future<http.Response> Function(http.Request)? override;

  Future<http.Response> handle(http.Request req) async {
    final key = '${req.method} ${req.url.path}';
    log.add(key);
    if (req.method == 'POST') bodies[key] = req.body;
    final custom = override;
    if (custom != null) return custom(req);
    if (key == 'GET /playlists') return jsonResponse(playlists);
    if (RegExp(r'^POST /playlists/\d+/tracks$').hasMatch(key)) {
      return jsonResponse({'ok': true});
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

final _song = track(3, title: 'Midnight Embers', artist: 'Kaito Mori');

/// A screen with one button that opens the sheet, as a song row does.
Widget _screen(TrackModel song, {FakeHandler? handler}) {
  return host(
    Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => showAddToPlaylistDialog(context, song),
            child: const Text('open'),
          ),
        ),
      ),
    ),
    handler: handler,
  );
}

Future<void> _show(
  WidgetTester tester, {
  TrackModel? song,
  double scale = 1,
  double height = 800,
}) async {
  setPhone(tester, textScale: scale, height: height);
  await tester.pumpWidget(_screen(song ?? _song));
  await tester.pump();
  await tester.tap(find.text('open'));
  await settleScreen(tester);
  await _settleRoute(tester);
}

Future<void> _settleRoute(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

Finder _row(int id) => find.byKey(Key('add-row-$id'));

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  group('layout and tokens', () {
    _serverTest('the sheet is surface2 with the hero radius on top', (
      tester,
      server,
    ) async {
      await _show(tester);
      expect(find.byType(BottomSheet), findsOneWidget);
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(BottomSheet),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color, _c.surface2);
      expect(material.shape, RoundedRectangleBorder(borderRadius: _r.sheetTop));
      // It reaches the screen edges and sits at the bottom.
      expect(tester.getBottomLeft(find.byType(BottomSheet)).dy, 800);
      expect(tester.getSize(find.byType(BottomSheet)).width, 360);
    });

    _serverTest('the sheet handle is 36 by 4, centred, with pill corners', (
      tester,
      server,
    ) async {
      await _show(tester);
      expect(find.byType(SheetHandle), findsOneWidget);
      final handle = find.byKey(const Key('sheet-handle'));
      expect(
        tester.getSize(handle),
        Size(_z.sheetHandleWidth, _z.sheetHandleHeight),
      );
      expect(tester.getCenter(handle).dx, 360 / 2);
      final deco =
          tester
                  .widget<DecoratedBox>(
                    find.descendant(
                      of: handle,
                      matching: find.byType(DecoratedBox),
                    ),
                  )
                  .decoration
              as BoxDecoration;
      expect(deco.borderRadius, _r.pillAll);
    });

    _serverTest('the title and the song, in the type scale', (
      tester,
      server,
    ) async {
      await _show(tester);
      final title = tester.widget<Text>(find.text('Add to playlist'));
      expect(title.style!.fontSize, _t.titleMedium.fontSize);
      expect(title.style!.fontFamily, 'Space Grotesk');
      expect(title.style!.color, _c.text);
      final song = tester.widget<Text>(find.text('Midnight Embers'));
      expect(song.style!.fontSize, _t.bodySmall.fontSize);
      expect(song.style!.color, _c.textSecondary);
      expect(song.maxLines, 1);
      expect(song.overflow, TextOverflow.ellipsis);
      // Both start at the gutter.
      expect(tester.getTopLeft(find.text('Add to playlist')).dx, _z.gutter);
      expect(tester.getTopLeft(find.text('Midnight Embers')).dx, _z.gutter);
    });

    _serverTest('a playlist is a 56 to 68 dp row: icon tile, name, count', (
      tester,
      server,
    ) async {
      await _show(tester);
      for (final id in [1, 2, 3]) {
        final size = tester.getSize(_row(id));
        expect(size.width, 360, reason: 'row $id');
        expect(size.height, inInclusiveRange(56, 68), reason: 'row $id');
      }
      expect(tester.getTopLeft(_row(2)).dy, tester.getBottomLeft(_row(1)).dy);

      final tile = find.byKey(const Key('add-row-icon-1'));
      expect(tester.getSize(tile), Size.square(_z.rowCover));
      final deco =
          tester.widget<DecoratedBox>(tile).decoration as BoxDecoration;
      expect(deco.borderRadius, _r.thumbAll);
      expect(
        deco.color,
        _c.fallbackAccent.withValues(alpha: TempoTokens.wash.tintTile),
      );
      final icon = tester.widget<Icon>(
        find.descendant(of: tile, matching: find.byType(Icon)),
      );
      expect(icon.color, _c.fallbackAccent);
      expect(tester.getTopLeft(tile).dx, _z.gutter);

      final name = tester.widget<Text>(find.text('Late Night Focus'));
      expect(name.style!.fontSize, _t.titleSmall.fontSize);
      expect(name.style!.color, _c.text);
      expect(name.maxLines, 1);
      final count = tester.widget<Text>(find.text('18 tracks'));
      expect(count.style!.fontSize, _t.bodySmall.fontSize);
      expect(count.style!.color, _c.textSecondary);
      expect(find.text('1 track'), findsOneWidget);
      // Icon tile, 12 dp, text.
      expect(
        tester.getTopLeft(find.text('Late Night Focus')).dx,
        _z.gutter + _z.rowCover + _sp.sm,
      );
    });

    _serverTest('rows are 48 dp or more to touch, and labelled', (
      tester,
      server,
    ) async {
      final handle = tester.ensureSemantics();
      await _show(tester);
      for (final id in [1, 2, 3]) {
        expect(
          tester.getSize(_row(id)).height,
          greaterThanOrEqualTo(_z.minTouch),
        );
      }
      expect(find.bySemanticsLabel('Gym, 12 tracks'), findsOneWidget);
      handle.dispose();
    });

    _serverTest('no blur or image filter', (tester, server) async {
      await _show(tester);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
    });
  });

  group('behaviour is unchanged', () {
    _serverTest('opening lists the playlists once, then shows the sheet', (
      tester,
      server,
    ) async {
      await _show(tester);
      expect(server.log, ['GET /playlists']);
      expect(find.text('Add to playlist'), findsOneWidget);
    });

    _serverTest('nothing shows until the list has arrived', (
      tester,
      server,
    ) async {
      final reply = Completer<http.Response>();
      server.override = (_) => reply.future;
      setPhone(tester);
      await tester.pumpWidget(_screen(_song));
      await tester.pump();
      await tester.tap(find.text('open'));
      await settleScreen(tester);
      expect(find.byType(BottomSheet), findsNothing);
      reply.complete(jsonResponse(server.playlists));
      await settleScreen(tester);
      await _settleRoute(tester);
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    _serverTest('a tap adds the song, closes the sheet and says so', (
      tester,
      server,
    ) async {
      await _show(tester);
      await tester.tap(find.text('Late Night Focus'));
      await settleScreen(tester);
      await _settleRoute(tester);
      expect(server.log, ['GET /playlists', 'POST /playlists/2/tracks']);
      expect(jsonDecode(server.bodies['POST /playlists/2/tracks']!), {
        'track_id': 3,
      });
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Added to Late Night Focus'), findsOneWidget);
    });

    _serverTest('the sheet stays until the server has answered the add', (
      tester,
      server,
    ) async {
      await _show(tester);
      final reply = Completer<http.Response>();
      server.override = (_) => reply.future;
      await tester.tap(find.text('Gym'));
      await settleScreen(tester);
      expect(server.log.last, 'POST /playlists/1/tracks');
      expect(find.byType(BottomSheet), findsOneWidget);
      reply.complete(jsonResponse({'ok': true}));
      await settleScreen(tester);
      await _settleRoute(tester);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Added to Gym'), findsOneWidget);
    });

    _serverTest('the snackbar uses the themed look', (tester, server) async {
      await _show(tester);
      await tester.tap(find.text('Gym'));
      await settleScreen(tester);
      await _settleRoute(tester);
      final bar = tester.widget<SnackBar>(find.byType(SnackBar));
      expect(bar.content, isA<Text>());
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(SnackBar),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color, _c.inverseSurface);
    });
  });

  group('empty, error and loading', () {
    _serverTest(
      'a failed list request shows nothing and asks for nothing more',
      (tester, server) async {
        server.override = (_) async => jsonResponse({'error': 'boom'}, 500);
        await _show(tester);
        expect(find.byType(BottomSheet), findsNothing);
        expect(server.log, ['GET /playlists']);
        expect(tester.takeException(), isNull);
      },
    );

    _serverTest('with no playlists the sheet says so', (tester, server) async {
      server.playlists = [];
      await _show(tester);
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('Add to playlist'), findsOneWidget);
      expect(find.text('No playlists yet'), findsOneWidget);
      expect(find.textContaining('Playlists tab'), findsOneWidget);
      expect(find.byKey(const Key('sheet-handle')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('long text, other scripts, many playlists', () {
    final odd = <String>[
      Edge.longTitle,
      Edge.arabic,
      Edge.hebrew,
      Edge.japanese,
      Edge.emoji,
      Edge.mixed,
    ];

    for (final scale in [1.0, 1.3]) {
      _serverTest('long, RTL, CJK and emoji names fit at ${scale}x text', (
        tester,
        server,
      ) async {
        server.playlists = [
          for (var i = 0; i < odd.length; i++) _pl(i + 1, odd[i], 1234567),
        ];
        await _show(
          tester,
          scale: scale,
          song: track(3, title: Edge.longTitle),
        );
        expect(tester.takeException(), isNull);
        final name = tester.widget<Text>(find.text(Edge.longTitle).last);
        expect(name.maxLines, 1);
        expect(name.overflow, TextOverflow.ellipsis);
        // The song under the title is cut too.
        expect(
          tester.widget<Text>(find.text(Edge.longTitle).first).maxLines,
          1,
        );
        await tester.drag(find.byType(ListView), const Offset(0, -400));
        await tester.pump();
        expect(tester.takeException(), isNull);
      });

      _serverTest('an RTL song title and the empty sheet fit at ${scale}x', (
        tester,
        server,
      ) async {
        server.playlists = [];
        await _show(
          tester,
          scale: scale,
          song: track(3, title: Edge.arabic),
        );
        expect(tester.takeException(), isNull);
        expect(find.text(Edge.arabic), findsOneWidget);
      });
    }

    _serverTest('thirty playlists scroll inside a sheet of at most 9/16', (
      tester,
      server,
    ) async {
      server.playlists = [for (var i = 1; i <= 30; i++) _pl(i, 'Mix $i', i)];
      await _show(tester, scale: 1.3);
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(BottomSheet)).height,
        lessThanOrEqualTo(800 * 9 / 16 + 0.5),
      );
      await tester.scrollUntilVisible(
        find.text('Mix 30'),
        300,
        scrollable: find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Scrollable),
        ),
      );
      expect(find.text('Mix 30'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    _serverTest('a short, zoomed screen does not overflow', (
      tester,
      server,
    ) async {
      await _show(tester, scale: 2, height: 420);
      expect(tester.takeException(), isNull);
      expect(find.byType(BottomSheet), findsOneWidget);
    });
  });
}
