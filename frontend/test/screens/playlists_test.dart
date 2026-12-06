import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/playlist_detail.dart';
import 'package:tempo/src/views/playlists.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/state_view.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/screen_harness.dart';

const _c = TempoTokens.colors;
const _t = TempoTokens.type;
const _z = TempoTokens.size;
const _r = TempoTokens.radius;
const _sp = TempoTokens.space;

Map<String, dynamic> _pl(int id, String name, int count) => {
  'id': id,
  'name': name,
  'track_count': count,
};

/// The fake server. It keeps a playlist table, so creating and deleting show
/// up in the next list; [override] replaces every answer (errors, delays).
class _Server {
  final log = <String>[];
  final bodies = <String, String>{};
  final playlists = <Map<String, dynamic>>[
    _pl(1, 'Gym', 12),
    _pl(2, 'Late Night Focus', 18),
    _pl(3, 'Road Trip', 34),
  ];
  Future<http.Response> Function(http.Request)? override;

  int get lists => log.where((l) => l == 'GET /playlists').length;

  /// What the screen asked for apart from the list of smart playlists, which
  /// is `smart_playlists_test.dart`'s to check.
  List<String> get legacyLog =>
      log.where((l) => !l.startsWith('GET /api/v1/playlists')).toList();

  Future<http.Response> handle(http.Request req) async {
    final key = '${req.method} ${req.url.path}';
    log.add(req.url.hasQuery ? '$key?${req.url.query}' : key);
    if (req.method == 'POST') bodies[key] = req.body;
    final custom = override;
    if (custom != null) return custom(req);
    if (key == 'GET /playlists') return jsonResponse(playlists);
    if (key == 'POST /playlists') {
      final id = playlists.length + 10;
      playlists.add(_pl(id, jsonDecode(req.body)['name'] as String, 0));
      return jsonResponse({'id': id});
    }
    final del = RegExp(r'^DELETE /playlists/(\d+)$').firstMatch(key);
    if (del != null) {
      playlists.removeWhere((p) => '${p['id']}' == del.group(1));
      return jsonResponse({'ok': true});
    }
    if (RegExp(r'^GET /playlists/\d+/tracks$').hasMatch(key)) {
      return jsonResponse(manyTracks(3));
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

Future<void> _open(
  WidgetTester tester, {
  FakeHandler? handler,
  double scale = 1,
  bool settle = true,
}) async {
  setPhone(tester, textScale: scale);
  await tester.pumpWidget(
    host(const Scaffold(body: PlaylistsView()), handler: handler),
  );
  await tester.pump();
  if (settle) await settleScreen(tester);
}

/// Lets a dialog or route finish opening or closing.
Future<void> _settleRoute(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Finder _tile(int id) => find.byKey(Key('playlist-tile-$id'));
Finder _newTile() => find.byKey(const Key('new-playlist-tile'));
Finder _dialog() => find.byType(AlertDialog);

Color _tileTop(WidgetTester tester, Finder within) {
  final box = tester.widget<DecoratedBox>(
    find.descendant(
      of: within,
      matching: find.byKey(const Key('cover-placeholder')),
    ),
  );
  final g = (box.decoration as BoxDecoration).gradient! as LinearGradient;
  return g.colors.first;
}

Color _over(Color accent, double alpha) =>
    Color.alphaBlend(accent.withValues(alpha: alpha), _c.bg);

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
    _serverTest('a count label, a big title and a 48 dp add button', (
      tester,
      server,
    ) async {
      await _open(tester);
      final title = tester.widget<Text>(find.text('Playlists'));
      expect(title.style!.fontSize, _t.displayLarge.fontSize);
      expect(title.style!.fontFamily, 'Space Grotesk');
      expect(title.style!.color, _c.text);

      final label = tester.widget<Text>(find.text('3 PLAYLISTS'));
      expect(label.style!.fontSize, _t.label.fontSize);
      expect(label.style!.color, _c.textSecondary);

      final add = tester.getSize(find.byTooltip('New playlist'));
      expect(add.width, greaterThanOrEqualTo(_z.minTouch));
      expect(add.height, greaterThanOrEqualTo(_z.minTouch));
      // The add button sits at the end of the header row.
      expect(
        tester.getTopRight(find.byTooltip('New playlist')).dx,
        lessThanOrEqualTo(360),
      );
      expect(
        tester.getTopLeft(find.byTooltip('New playlist')).dx,
        greaterThan(360 / 2),
      );
    });

    _serverTest('a single playlist reads "1 PLAYLIST"', (tester, server) async {
      server.playlists
        ..clear()
        ..add(_pl(1, 'Gym', 1));
      await _open(tester);
      expect(find.text('1 PLAYLIST'), findsOneWidget);
      expect(find.text('1 track'), findsOneWidget);
    });

    _serverTest('tiles are a two column grid inside the 16 dp gutter', (
      tester,
      server,
    ) async {
      await _open(tester);
      const width = (360 - 2 * 16 - 12) / 2;
      for (final id in [1, 2, 3]) {
        expect(tester.getSize(_tile(id)).width, width, reason: 'tile $id');
      }
      expect(tester.getTopLeft(_tile(1)).dx, _z.gutter);
      expect(tester.getTopLeft(_tile(2)).dx, _z.gutter + width + _sp.sm);
      expect(tester.getTopLeft(_tile(2)).dy, tester.getTopLeft(_tile(1)).dy);
      // The third playlist starts a new row.
      expect(tester.getTopLeft(_tile(3)).dx, _z.gutter);
      expect(
        tester.getTopLeft(_tile(3)).dy,
        greaterThan(tester.getBottomLeft(_tile(1)).dy),
      );
      expect(
        tester.getTopLeft(_tile(3)).dy - tester.getBottomLeft(_tile(1)).dy,
        _sp.md,
      );
    });

    _serverTest('a tile is a square card-radius accent tile, name and count', (
      tester,
      server,
    ) async {
      await _open(tester);
      final cover = find.descendant(
        of: _tile(1),
        matching: find.byType(TempoCover),
      );
      const width = (360 - 2 * 16 - 12) / 2;
      expect(tester.getSize(cover), const Size.square(width));
      final clip = tester.widget<ClipRRect>(
        find.descendant(of: cover, matching: find.byType(ClipRRect)),
      );
      expect(clip.borderRadius, _r.cardAll);

      final name = tester.widget<Text>(find.text('Gym'));
      expect(name.style!.fontSize, _t.cardTitle.fontSize);
      expect(name.style!.fontFamily, 'Space Grotesk');
      expect(name.style!.color, _c.text);
      expect(name.maxLines, 1);
      expect(name.overflow, TextOverflow.ellipsis);
      final count = tester.widget<Text>(find.text('12 tracks'));
      expect(count.style!.fontSize, _t.bodySmall.fontSize);
      expect(count.style!.color, _c.textSecondary);
      // 12 dp between the cover and the name.
      expect(
        tester.getTopLeft(find.text('Gym')).dy - tester.getBottomLeft(cover).dy,
        _sp.sm,
      );
    });

    _serverTest('with nothing playing the tiles use the fallback accent', (
      tester,
      server,
    ) async {
      await _open(tester);
      expect(
        _tileTop(tester, _tile(1)),
        _over(_c.fallbackAccent, TempoTokens.wash.coverTileTop),
      );
    });

    _serverTest('the tiles take the accent of the song that is playing', (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      await _open(tester, handler: handler);
      handler.nowPlaying(track(1, accent: '#3FD6D3'));
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(seconds: 1));
      expect(
        _tileTop(tester, _tile(2)),
        _over(const Color(0xFF3FD6D3), TempoTokens.wash.coverTileTop),
      );
    });

    _serverTest('New playlist ends the grid: outlined, card radius, 120 dp', (
      tester,
      server,
    ) async {
      await _open(tester);
      // Three playlists fill the first column of row two; the new tile is next.
      expect(tester.getTopLeft(_newTile()).dy, tester.getTopLeft(_tile(3)).dy);
      expect(
        tester.getTopLeft(_newTile()).dx,
        greaterThan(tester.getTopLeft(_tile(3)).dx),
      );
      final box = tester.widget<DecoratedBox>(
        find.descendant(
          of: _newTile(),
          matching: find.byKey(const Key('new-playlist-outline')),
        ),
      );
      final deco = box.decoration as BoxDecoration;
      expect(deco.borderRadius, _r.cardAll);
      expect((deco.border! as Border).top.color, _c.outline);
      expect(
        tester.getSize(find.byKey(const Key('new-playlist-outline'))).height,
        _z.mosaicSmall,
      );
      expect(
        find.descendant(
          of: _newTile(),
          matching: find.byIcon(Icons.add_rounded),
        ),
        findsOneWidget,
      );
      final label = tester.widget<Text>(
        find.descendant(of: _newTile(), matching: find.text('New playlist')),
      );
      expect(label.style!.fontSize, _t.cardTitle.fontSize);
    });

    _serverTest('no blur or image filter, and no image to fail', (
      tester,
      server,
    ) async {
      await _open(tester);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(find.byKey(const Key('cover-placeholder')), findsNWidgets(3));
    });

    _serverTest('every tile is at least 48 dp to touch, and has a label', (
      tester,
      server,
    ) async {
      final handle = tester.ensureSemantics();
      await _open(tester);
      for (final id in [1, 2, 3]) {
        final size = tester.getSize(_tile(id));
        expect(size.width, greaterThanOrEqualTo(_z.minTouch));
        expect(size.height, greaterThanOrEqualTo(_z.minTouch));
      }
      expect(find.bySemanticsLabel(RegExp('Gym, 12 tracks')), findsOneWidget);
      expect(find.bySemanticsLabel('New playlist'), findsWidgets);
      handle.dispose();
    });
  });

  group('behaviour is unchanged', () {
    _serverTest('opening the screen lists the playlists once', (
      tester,
      server,
    ) async {
      await _open(tester);
      expect(
        server.log,
        unorderedEquals(['GET /playlists', 'GET /api/v1/playlists?limit=500']),
      );
    });

    _serverTest('a tap opens that playlist; coming back reloads the list', (
      tester,
      server,
    ) async {
      await _open(tester);
      await tester.tap(find.text('Late Night Focus'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await settleScreen(tester);
      expect(find.byType(PlaylistDetailView), findsOneWidget);
      expect(
        tester
            .widget<PlaylistDetailView>(find.byType(PlaylistDetailView))
            .playlist
            .id,
        2,
      );
      expect(server.log, contains('GET /playlists/2/tracks?limit=20&offset=0'));
      expect(server.lists, 1);

      Navigator.of(tester.element(find.byType(PlaylistDetailView))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await settleScreen(tester);
      expect(find.byType(PlaylistDetailView), findsNothing);
      expect(server.lists, 2);
    });

    _serverTest('a long press asks first; Cancel sends nothing', (
      tester,
      server,
    ) async {
      await _open(tester);
      await tester.longPress(find.text('Gym'));
      await tester.pump();
      await _settleRoute(tester);
      expect(find.text('Delete playlist?'), findsOneWidget);
      expect(find.textContaining('"Gym"'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _settleRoute(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(server.legacyLog, ['GET /playlists']);
    });

    _serverTest('confirming sends DELETE for that playlist and reloads', (
      tester,
      server,
    ) async {
      await _open(tester);
      await tester.longPress(find.text('Late Night Focus'));
      await tester.pump();
      await _settleRoute(tester);
      await tester.tap(find.text('Delete'));
      await _settleRoute(tester);
      await settleScreen(tester);
      expect(server.legacyLog, [
        'GET /playlists',
        'DELETE /playlists/2',
        'GET /playlists',
      ]);
      expect(find.text('Late Night Focus'), findsNothing);
      expect(find.text('2 PLAYLISTS'), findsOneWidget);
    });

    _serverTest('the add button and the New playlist tile open the dialog', (
      tester,
      server,
    ) async {
      await _open(tester);
      await tester.tap(find.byTooltip('New playlist'));
      await tester.pump();
      await _settleRoute(tester);
      expect(_dialog(), findsOneWidget);
      expect(
        find.descendant(of: _dialog(), matching: find.text('New playlist')),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await _settleRoute(tester);
      expect(_dialog(), findsNothing);

      await tester.tap(_newTile());
      await tester.pump();
      await _settleRoute(tester);
      expect(_dialog(), findsOneWidget);
      // Opening and cancelling never touches the server.
      expect(server.legacyLog, ['GET /playlists']);
    });

    _serverTest('creating posts the trimmed name as json, then reloads', (
      tester,
      server,
    ) async {
      await _open(tester);
      await tester.tap(find.byTooltip('New playlist'));
      await tester.pump();
      await _settleRoute(tester);
      await tester.enterText(find.byType(TextField), '  Mix  ');
      await tester.tap(find.text('Create'));
      await _settleRoute(tester);
      await settleScreen(tester);
      expect(server.legacyLog, [
        'GET /playlists',
        'POST /playlists',
        'GET /playlists',
      ]);
      expect(jsonDecode(server.bodies['POST /playlists']!), {'name': 'Mix'});
      expect(find.text('Mix'), findsOneWidget);
      expect(find.text('4 PLAYLISTS'), findsOneWidget);
    });

    _serverTest('a blank name keeps the dialog open and posts nothing', (
      tester,
      server,
    ) async {
      await _open(tester);
      await tester.tap(find.byTooltip('New playlist'));
      await tester.pump();
      await _settleRoute(tester);
      await tester.enterText(find.byType(TextField), '   ');
      await tester.tap(find.text('Create'));
      await _settleRoute(tester);
      expect(_dialog(), findsOneWidget);
      expect(server.legacyLog, ['GET /playlists']);
    });

    _serverTest('pull to refresh reloads; a failed refresh keeps the list', (
      tester,
      server,
    ) async {
      await _open(tester);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await settleScreen(tester);
      expect(server.lists, 2);

      server.override = (_) async => jsonResponse({'error': 'x'}, 500);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await settleScreen(tester);
      expect(server.lists, 3);
      expect(find.text('Gym'), findsOneWidget);
      expect(find.byType(TempoStateView), findsNothing);
    });

    _serverTest('dialogs use the theme: sheet colour, hero radius, danger', (
      tester,
      server,
    ) async {
      await _open(tester);
      await tester.longPress(find.text('Gym'));
      await tester.pump();
      await _settleRoute(tester);
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(Dialog),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color, _c.surface2);
      expect(material.shape, RoundedRectangleBorder(borderRadius: _r.heroAll));
      final delete = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Delete'),
      );
      expect(delete.style!.backgroundColor!.resolve({}), _c.danger);
      expect(delete.style!.foregroundColor!.resolve({}), _c.onAccentDark);
      expect(find.text('Delete'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _settleRoute(tester);

      await tester.tap(find.byTooltip('New playlist'));
      await tester.pump();
      await _settleRoute(tester);
      final field = tester.widget<TextField>(
        find.descendant(of: _dialog(), matching: find.byType(TextField)),
      );
      // The field must stand out from the dialog, which is surface2.
      expect(field.decoration!.fillColor, _c.surface3);
      expect(field.decoration!.hintText, 'Playlist name');
      expect(find.text('Create'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
    });
  });

  group('empty, error and loading states', () {
    _serverTest('no playlists: a state view with a way to create one', (
      tester,
      server,
    ) async {
      server.playlists.clear();
      await _open(tester);
      expect(find.byType(TempoStateView), findsOneWidget);
      expect(find.text('No playlists yet'), findsOneWidget);
      expect(find.text('Playlists'), findsOneWidget);
      expect(_newTile(), findsNothing);
      await tester.tap(find.text('Create one'));
      await tester.pump();
      await _settleRoute(tester);
      expect(_dialog(), findsOneWidget);
    });

    _serverTest('a server error shows a retry that loads the list again', (
      tester,
      server,
    ) async {
      server.override = (_) async => jsonResponse({'error': 'boom'}, 500);
      await _open(tester);
      expect(find.byType(TempoStateView), findsOneWidget);
      expect(find.text("Can't load playlists"), findsOneWidget);
      expect(find.text('No playlists yet'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      // The title stays so the screen does not jump.
      expect(find.text('Playlists'), findsOneWidget);

      server.override = null;
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await settleScreen(tester);
      expect(server.lists, 2);
      expect(find.byType(TempoStateView), findsNothing);
      expect(find.text('Gym'), findsOneWidget);
    });

    _serverTest('an unreachable server shows the same retry', (
      tester,
      server,
    ) async {
      server.override = (_) async => throw http.ClientException('refused');
      await _open(tester);
      expect(find.text("Can't load playlists"), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    _serverTest('while loading: the title and a spinner, no state view', (
      tester,
      server,
    ) async {
      final reply = Completer<http.Response>();
      server.override = (req) => req.url.path == '/playlists'
          ? reply.future
          : Future.value(http.Response('not found', 404));
      await _open(tester);
      expect(find.text('Playlists'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(TempoStateView), findsNothing);
      expect(_newTile(), findsNothing);

      reply.complete(jsonResponse(server.playlists));
      await settleScreen(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Gym'), findsOneWidget);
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
        server.playlists
          ..clear()
          ..addAll([
            for (var i = 0; i < odd.length; i++)
              _pl(i + 1, odd[i], 1234567 + i),
          ]);
        await _open(tester, scale: scale);
        expect(tester.takeException(), isNull);
        final name = tester.widget<Text>(find.text(Edge.longTitle));
        expect(name.maxLines, 1);
        expect(name.overflow, TextOverflow.ellipsis);
        await tester.scrollUntilVisible(
          _newTile(),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(tester.takeException(), isNull);
      });

      _serverTest('the delete and create dialogs fit at ${scale}x text', (
        tester,
        server,
      ) async {
        server.playlists
          ..clear()
          ..add(_pl(1, Edge.longTitle, 3));
        await _open(tester, scale: scale);
        await tester.longPress(find.byKey(const Key('playlist-tile-1')));
        await tester.pump();
        await _settleRoute(tester);
        expect(find.text('Delete playlist?'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Cancel'));
        await _settleRoute(tester);
        await tester.tap(find.byTooltip('New playlist'));
        await tester.pump();
        await _settleRoute(tester);
        await tester.enterText(find.byType(TextField), Edge.arabic * 3);
        await tester.pump();
        expect(tester.takeException(), isNull);
      });

      _serverTest('the empty and error states fit at ${scale}x text', (
        tester,
        server,
      ) async {
        server.playlists.clear();
        await _open(tester, scale: scale);
        expect(find.text('No playlists yet'), findsOneWidget);
        expect(tester.takeException(), isNull);
        server.override = (_) async => jsonResponse({}, 500);
        await tester.pumpWidget(const SizedBox());
        await _open(tester, scale: scale);
        expect(find.text("Can't load playlists"), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    _serverTest('thirty playlists scroll to the New playlist tile', (
      tester,
      server,
    ) async {
      server.playlists
        ..clear()
        ..addAll([for (var i = 1; i <= 30; i++) _pl(i, 'Mix $i', i)]);
      await _open(tester, scale: 1.3);
      expect(find.text('30 PLAYLISTS'), findsOneWidget);
      await tester.scrollUntilVisible(
        _newTile(),
        400,
        scrollable: find.byType(Scrollable).first,
      );
      expect(_newTile(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    _serverTest('a short, zoomed screen scrolls the state view', (
      tester,
      server,
    ) async {
      server.playlists.clear();
      setPhone(tester, height: 420, textScale: 2);
      await tester.pumpWidget(host(const Scaffold(body: PlaylistsView())));
      await tester.pump();
      await settleScreen(tester);
      expect(tester.takeException(), isNull);
    });

    _serverTest('works without a surrounding scaffold too', (
      tester,
      server,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(host(const PlaylistsView()));
      await tester.pump();
      await settleScreen(tester);
      expect(find.text('Gym'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
