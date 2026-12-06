import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/models/playlist.dart';
import 'package:tempo/src/models/smart_rules.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/playlist_detail.dart';
import 'package:tempo/src/views/playlists.dart';
import 'package:tempo/src/views/smart_playlist_editor.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/screen_harness.dart';

const _c = TempoTokens.colors;

Map<String, dynamic> _plain(int id, String name, int count) => {
  'id': id,
  'name': name,
  'track_count': count,
};

Map<String, dynamic> _builtIn(int id, String name, int count) => {
  'id': id,
  'name': name,
  'track_count': count,
  'smart': true,
  'builtin': true,
};

Map<String, dynamic> _mine(
  int id,
  String name,
  int count,
  Map<String, dynamic> rules,
) => {
  'id': id,
  'name': name,
  'track_count': count,
  'smart': true,
  'rules': rules,
};

/// The fake server: the legacy playlist list and delete the app already used,
/// and the v1 smart playlist routes. [override] replaces every answer.
class _Server {
  final log = <String>[];
  final bodies = <String, String>{};

  final plain = <Map<String, dynamic>>[_plain(1, 'Gym', 12)];
  final smart = <Map<String, dynamic>>[
    _builtIn(-1, 'Recently added', 100),
    _builtIn(-2, 'Most played', 40),
    _builtIn(-1990, '1990s', 31),
    _mine(8, '90s rock', 5, {'genre': 'rock', 'decade': 1990}),
  ];

  /// Tracks of each smart playlist, paged by an opaque cursor "after-N".
  int smartTrackCount = 25;
  final pageSizes = <int>[];

  /// What the preview answers for a rule set.
  int Function(Map<String, dynamic> rules) previewCount = (rules) {
    var n = 100;
    if (rules['genre'] == 'rock') n = 12;
    if (rules['liked'] == true) n = 3;
    final limit = rules['limit'];
    if (limit is int && limit < n) n = limit;
    return n;
  };

  /// Held back preview answers, in the order they were asked.
  final held = <Completer<http.Response>>[];
  bool holdPreviews = false;

  Future<http.Response> Function(http.Request)? override;

  List<String> get previews =>
      log.where((l) => l == 'POST /api/v1/smart-playlists/preview').toList();

  Map<String, dynamic> previewBody(int i) =>
      jsonDecode(bodiesOf('POST /api/v1/smart-playlists/preview')[i])
          as Map<String, dynamic>;

  final _all = <String, List<String>>{};
  List<String> bodiesOf(String key) => _all[key] ?? const [];

  Future<http.Response> handle(http.Request req) async {
    final key = '${req.method} ${req.url.path}';
    log.add(req.url.hasQuery ? '$key?${req.url.query}' : key);
    if (req.method != 'GET') {
      bodies[key] = req.body;
      _all.putIfAbsent(key, () => []).add(req.body);
    }
    final custom = override;
    if (custom != null) return custom(req);

    if (key == 'GET /playlists') return jsonResponse(plain);
    if (key == 'GET /api/v1/playlists') {
      return jsonResponse({
        'items': [...smart, ...plain],
        'next': null,
      });
    }
    final tracks = RegExp(
      r'^GET /api/v1/playlists/(-?\d+)/tracks$',
    ).firstMatch(key);
    if (tracks != null) {
      final limit = int.parse(req.url.queryParameters['limit']!);
      pageSizes.add(limit);
      final after = req.url.queryParameters['after'];
      final start = after == null ? 0 : int.parse(after.split('-').last);
      final end = (start + limit).clamp(0, smartTrackCount);
      return jsonResponse({
        'items': manyTracks(smartTrackCount).sublist(start, end),
        'next': end < smartTrackCount ? 'after-$end' : null,
      });
    }
    if (key == 'POST /api/v1/smart-playlists/preview') {
      if (holdPreviews) {
        final gate = Completer<http.Response>();
        held.add(gate);
        return gate.future;
      }
      final rules =
          (jsonDecode(req.body) as Map<String, dynamic>)['rules']
              as Map<String, dynamic>;
      final limit = rules['limit'];
      if (limit is int && limit > 5000) {
        return jsonResponse({
          'error': {
            'code': 'bad_request',
            'message': 'The limit rule must be between 0 and 5000.',
          },
        }, 400);
      }
      return jsonResponse({'count': previewCount(rules)});
    }
    if (key == 'POST /api/v1/smart-playlists') {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final made = _mine(
        20,
        body['name'] as String,
        7,
        body['rules'] as Map<String, dynamic>,
      );
      smart.add(made);
      return jsonResponse(made, 201);
    }
    final patch = RegExp(
      r'^PATCH /api/v1/smart-playlists/(\d+)$',
    ).firstMatch(key);
    if (patch != null) {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final i = smart.indexWhere((p) => '${p['id']}' == patch.group(1));
      if (i < 0) return http.Response('not found', 404);
      smart[i] = {
        ...smart[i],
        if (body['name'] != null) 'name': body['name'],
        if (body['rules'] != null) 'rules': body['rules'],
      };
      return jsonResponse(smart[i]);
    }
    final del = RegExp(r'^DELETE /api/v1/playlists/(\d+)$').firstMatch(key);
    if (del != null) {
      smart.removeWhere((p) => '${p['id']}' == del.group(1));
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

Future<void> _openTab(
  WidgetTester tester, {
  FakeHandler? handler,
  double scale = 1,
}) async {
  setPhone(tester, textScale: scale);
  await tester.pumpWidget(
    host(const Scaffold(body: PlaylistsView()), handler: handler),
  );
  await tester.pump();
  await settleScreen(tester);
}

Future<void> _openDetail(
  WidgetTester tester,
  PlaylistModel playlist, {
  FakeHandler? handler,
  double scale = 1,
}) async {
  setPhone(tester, textScale: scale);
  await tester.pumpWidget(
    host(PlaylistDetailView(playlist: playlist), handler: handler),
  );
  await tester.pump();
  await settleScreen(tester);
}

Future<void> _openEditor(
  WidgetTester tester, {
  PlaylistModel? playlist,
  double scale = 1,
}) async {
  setPhone(tester, textScale: scale);
  await tester.pumpWidget(host(SmartPlaylistEditor(playlist: playlist)));
  await tester.pump();
  await settleScreen(tester);
}

Future<void> _settleRoute(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
  await settleScreen(tester);
}

/// Waits out the editor's pause after a change, then for the answer.
Future<void> _previewSettles(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 500));
  await settleScreen(tester);
}

Finder _tile(int id) => find.byKey(Key('playlist-tile-$id'));
Finder _badgeIn(Finder within) =>
    find.descendant(of: within, matching: find.byKey(const Key('smart-badge')));

String? _preview(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('smart-preview'))).data;

Future<void> _addRule(WidgetTester tester, String field) async {
  // At a large text size the button can be below the fold: scroll to it.
  await tester.ensureVisible(find.byKey(const Key('smart-add-rule')));
  await tester.pump();
  await tester.tap(find.byKey(const Key('smart-add-rule')));
  await _settleRoute(tester);
  await tester.tap(find.byKey(Key('rule-option-$field')));
  await _settleRoute(tester);
}

Future<void> _type(WidgetTester tester, String key, String text) async {
  await tester.enterText(find.byKey(Key(key)), text);
  await tester.pump();
}

const _mineModel = PlaylistModel(
  id: 8,
  name: '90s rock',
  trackCount: 5,
  smart: true,
  rules: SmartRules(genre: 'rock', decade: 1990),
);

const _recentlyAdded = PlaylistModel(
  id: -1,
  name: 'Recently added',
  trackCount: 100,
  smart: true,
  builtIn: true,
);

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  group('the Playlists tab', () {
    _serverTest('lists the smart playlists first, then the ordinary ones', (
      tester,
      server,
    ) async {
      await _openTab(tester);
      for (final id in [-1, -2, -1990, 8, 1]) {
        expect(_tile(id), findsOneWidget, reason: 'tile $id');
      }
      final order = [
        for (final id in [-1, -2, -1990, 8, 1]) tester.getTopLeft(_tile(id)),
      ];
      // Two to a row: reading order is top to bottom, left to right.
      for (var i = 1; i < order.length; i++) {
        final before = order[i - 1];
        final now = order[i];
        expect(
          now.dy > before.dy || (now.dy == before.dy && now.dx > before.dx),
          isTrue,
          reason: 'tile $i comes after tile ${i - 1}',
        );
      }
      expect(find.text('5 PLAYLISTS'), findsOneWidget);
    });

    _serverTest('marks every smart playlist with a badge, and no other', (
      tester,
      server,
    ) async {
      await _openTab(tester);
      for (final id in [-1, -2, -1990, 8]) {
        expect(_badgeIn(_tile(id)), findsOneWidget, reason: 'tile $id');
        expect(
          find.descendant(of: _tile(id), matching: find.text('Smart')),
          findsOneWidget,
        );
      }
      expect(_badgeIn(_tile(1)), findsNothing);
      expect(find.byKey(const Key('smart-badge')), findsNWidgets(4));
    });

    _serverTest('a smart tile says so to a screen reader', (
      tester,
      server,
    ) async {
      final handle = tester.ensureSemantics();
      await _openTab(tester);
      expect(
        find.bySemanticsLabel(
          RegExp(r'Recently added, smart playlist, 100 tracks'),
        ),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel(RegExp(r'^Gym, 12 tracks')), findsOneWidget);
      handle.dispose();
    });

    _serverTest('keeps the layout of an ordinary tile', (tester, server) async {
      await _openTab(tester);
      expect(
        tester.getSize(_tile(-1)),
        tester.getSize(_tile(1)),
        reason: 'a smart tile is as big as an ordinary one',
      );
      expect(tester.takeException(), isNull);
    });

    _serverTest('with no smart playlists on the server it looks as before', (
      tester,
      server,
    ) async {
      server.smart.clear();
      await _openTab(tester);
      expect(_tile(1), findsOneWidget);
      expect(find.byKey(const Key('smart-badge')), findsNothing);
      expect(find.text('1 PLAYLIST'), findsOneWidget);
    });

    _serverTest('an older server without the route shows only its playlists', (
      tester,
      server,
    ) async {
      server.override = (req) async {
        if (req.url.path == '/playlists') return jsonResponse(server.plain);
        return http.Response('not found', 404);
      };
      await _openTab(tester);
      expect(_tile(1), findsOneWidget);
      expect(find.byKey(const Key('smart-badge')), findsNothing);
      expect(find.text("Can't load playlists"), findsNothing);
    });

    _serverTest('a failure to load the smart ones is shown, with Retry', (
      tester,
      server,
    ) async {
      server.override = (req) async {
        if (req.url.path == '/playlists') return jsonResponse(server.plain);
        return jsonResponse({
          'error': {'code': 'internal', 'message': 'Something broke.'},
        }, 500);
      };
      await _openTab(tester);
      expect(find.text("Can't load playlists"), findsOneWidget);
      expect(find.text('Something broke.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });

    _serverTest('tapping a smart playlist opens it', (tester, server) async {
      await _openTab(tester);
      await tester.tap(_tile(-1990));
      await _settleRoute(tester);
      expect(find.byType(PlaylistDetailView), findsOneWidget);
      expect(
        server.log,
        contains(startsWith('GET /api/v1/playlists/-1990/tracks')),
      );
    });

    _serverTest(
      'a built-in cannot be deleted or edited: long press does nothing',
      (tester, server) async {
        await _openTab(tester);
        await tester.longPress(_tile(-1));
        await _settleRoute(tester);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('Edit rules'), findsNothing);
        expect(find.text('Delete'), findsNothing);
      },
    );

    _serverTest(
      'long press on a smart playlist of mine offers edit and delete',
      (tester, server) async {
        await _openTab(tester);
        await tester.longPress(_tile(8));
        await _settleRoute(tester);
        expect(find.text('Edit rules'), findsOneWidget);
        expect(find.text('Delete'), findsOneWidget);
      },
    );

    _serverTest('delete asks first, then removes it and reloads', (
      tester,
      server,
    ) async {
      await _openTab(tester);
      await tester.longPress(_tile(8));
      await _settleRoute(tester);
      await tester.tap(find.text('Delete'));
      await _settleRoute(tester);
      expect(find.text('Delete playlist?'), findsOneWidget);
      expect(
        server.log.where((l) => l.startsWith('DELETE')),
        isEmpty,
        reason: 'nothing is deleted before the answer',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await _settleRoute(tester);
      expect(server.log, contains('DELETE /api/v1/playlists/8'));
      expect(_tile(8), findsNothing);
      expect(_tile(1), findsOneWidget);
    });

    _serverTest('edit rules opens the editor with the rules filled in', (
      tester,
      server,
    ) async {
      await _openTab(tester);
      await tester.longPress(_tile(8));
      await _settleRoute(tester);
      await tester.tap(find.text('Edit rules'));
      await _settleRoute(tester);
      expect(find.byType(SmartPlaylistEditor), findsOneWidget);
      expect(find.byKey(const Key('rule-genre')), findsOneWidget);
      expect(find.byKey(const Key('rule-decade')), findsOneWidget);
    });

    _serverTest('the header has a button for a new smart playlist', (
      tester,
      server,
    ) async {
      await _openTab(tester);
      final button = find.byTooltip('New smart playlist');
      expect(button, findsOneWidget);
      expect(
        tester.getSize(button).width,
        greaterThanOrEqualTo(TempoTokens.size.minTouch),
      );
      await tester.tap(button);
      await _settleRoute(tester);
      expect(find.byType(SmartPlaylistEditor), findsOneWidget);
      expect(find.text('New smart playlist'), findsWidgets);
    });

    _serverTest('saving a new one brings it into the list', (
      tester,
      server,
    ) async {
      await _openTab(tester);
      await tester.tap(find.byTooltip('New smart playlist'));
      await _settleRoute(tester);
      await _type(tester, 'smart-name', 'Liked favourites');
      await _addRule(tester, 'liked');
      await tester.tap(find.byKey(const Key('smart-save')));
      await _settleRoute(tester);
      expect(find.byType(SmartPlaylistEditor), findsNothing);
      expect(_tile(20), findsOneWidget);
      expect(find.text('Liked favourites'), findsOneWidget);
      expect(_badgeIn(_tile(20)), findsOneWidget);
    });

    _serverTest('fits at twice the text size without overflow', (
      tester,
      server,
    ) async {
      await _openTab(tester, scale: 2);
      expect(tester.takeException(), isNull);
      expect(_badgeIn(_tile(-1)), findsOneWidget);
    });
  });

  group('a smart playlist opened', () {
    _serverTest('shows the badge, its name and its tracks', (
      tester,
      server,
    ) async {
      await _openDetail(tester, _recentlyAdded);
      expect(find.text('Recently added'), findsOneWidget);
      expect(find.byKey(const Key('smart-badge')), findsOneWidget);
      expect(find.text('Track 1'), findsOneWidget);
      expect(
        server.log,
        contains(startsWith('GET /api/v1/playlists/-1/tracks')),
      );
      expect(
        server.log.where((l) => l.contains('offset')),
        isEmpty,
        reason: 'a smart playlist is paged by cursor, never offset',
      );
    });

    _serverTest('has no remove control: rows cannot be swiped away', (
      tester,
      server,
    ) async {
      await _openDetail(tester, _recentlyAdded);
      expect(find.byType(Dismissible), findsNothing);
      await tester.drag(find.text('Track 1'), const Offset(-300, 0));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Track 1'), findsOneWidget);
      expect(server.log.where((l) => l.startsWith('DELETE')), isEmpty);
    });

    _serverTest('an ordinary playlist still can be swiped to remove', (
      tester,
      server,
    ) async {
      server.override = (req) async {
        if (req.url.path == '/playlists/1/tracks') {
          return jsonResponse(manyTracks(3));
        }
        return http.Response('not found', 404);
      };
      await _openDetail(
        tester,
        const PlaylistModel(id: 1, name: 'Gym', trackCount: 3),
      );
      expect(find.byType(Dismissible), findsNWidgets(3));
      expect(find.byKey(const Key('smart-badge')), findsNothing);
    });

    _serverTest('plays the whole playlist, following the cursor to the end', (
      tester,
      server,
    ) async {
      final handler = FakeHandler();
      await _openDetail(tester, _recentlyAdded, handler: handler);
      await tester.tap(find.text('Track 2'));
      await tester.pump();
      await settleScreen(tester);
      expect(handler.loaded, hasLength(1));
      expect(
        handler.loaded.single.map((t) => t.id),
        [for (var i = 1; i <= 25; i++) i],
        reason: 'all 25 tracks, not just the first page of 20',
      );
      expect(handler.loadedIndex.single, 1);
      final afters = server.log
          .where((l) => l.contains('after='))
          .map(
            (l) => Uri.parse(
              'http://x/${l.split(' ').last}',
            ).queryParameters['after'],
          );
      expect(afters, contains('after-20'));
    });

    _serverTest('the play button plays from the top', (tester, server) async {
      final handler = FakeHandler();
      await _openDetail(tester, _recentlyAdded, handler: handler);
      await tester.tap(find.bySemanticsLabel('Play all'));
      await tester.pump();
      await settleScreen(tester);
      expect(handler.loadedIndex.single, 0);
      expect(handler.loaded.single, hasLength(25));
    });

    _serverTest('an empty one says that nothing matches, not "add songs"', (
      tester,
      server,
    ) async {
      server.smartTrackCount = 0;
      await _openDetail(tester, _mineModel);
      expect(find.text('No tracks match yet'), findsOneWidget);
      expect(find.textContaining('Songs you add'), findsNothing);
    });

    _serverTest('a built-in has no edit button', (tester, server) async {
      await _openDetail(tester, _recentlyAdded);
      expect(find.byTooltip('Edit rules'), findsNothing);
    });

    _serverTest('one of mine has an edit button that opens the editor', (
      tester,
      server,
    ) async {
      await _openDetail(tester, _mineModel);
      expect(find.byTooltip('Edit rules'), findsOneWidget);
      await tester.tap(find.byTooltip('Edit rules'));
      await _settleRoute(tester);
      expect(find.byType(SmartPlaylistEditor), findsOneWidget);
    });

    _serverTest('a failed page can be retried', (tester, server) async {
      var fail = true;
      final inner = server.handle;
      server.override = (req) async {
        if (fail && req.url.path.endsWith('/tracks')) {
          return jsonResponse({
            'error': {'code': 'internal', 'message': 'Something broke.'},
          }, 500);
        }
        server.override = null;
        return inner(req);
      };
      await _openDetail(tester, _recentlyAdded);
      expect(find.text("Can't load this playlist"), findsOneWidget);
      fail = false;
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await settleScreen(tester);
      expect(find.text('Track 1'), findsOneWidget);
    });
  });

  group('the editor', () {
    _serverTest(
      'starts with a name field, no rules and a count of everything',
      (tester, server) async {
        await _openEditor(tester);
        expect(find.text('New smart playlist'), findsOneWidget);
        expect(find.byKey(const Key('smart-name')), findsOneWidget);
        expect(find.byKey(const Key('smart-add-rule')), findsOneWidget);
        expect(find.byKey(const Key('smart-limit')), findsOneWidget);
        expect(find.byKey(const Key('rule-genre')), findsNothing);
        expect(_preview(tester), '100 tracks match');
        expect(server.previewBody(0), {'rules': <String, dynamic>{}});
      },
    );

    _serverTest('Save waits for a name', (tester, server) async {
      await _openEditor(tester);
      FilledButton save() =>
          tester.widget<FilledButton>(find.byKey(const Key('smart-save')));
      expect(save().onPressed, isNull);
      await _type(tester, 'smart-name', '   ');
      expect(save().onPressed, isNull);
      await _type(tester, 'smart-name', 'Rock');
      expect(save().onPressed, isNotNull);
    });

    _serverTest('adding a rule lists only the fields not used yet', (
      tester,
      server,
    ) async {
      await _openEditor(tester);
      await tester.tap(find.byKey(const Key('smart-add-rule')));
      await _settleRoute(tester);
      for (final field in [
        'artist',
        'album',
        'genre',
        'year',
        'year_min',
        'year_max',
        'decade',
        'played_within_days',
        'added_within_days',
        'min_plays',
        'max_plays',
        'liked',
      ]) {
        expect(
          find.byKey(Key('rule-option-$field')),
          findsOneWidget,
          reason: field,
        );
      }
      await tester.tap(find.byKey(const Key('rule-option-genre')));
      await _settleRoute(tester);
      expect(find.byKey(const Key('rule-genre')), findsOneWidget);

      await tester.tap(find.byKey(const Key('smart-add-rule')));
      await _settleRoute(tester);
      expect(find.byKey(const Key('rule-option-genre')), findsNothing);
      expect(find.byKey(const Key('rule-option-artist')), findsOneWidget);
    });

    _serverTest('a typed value changes the count while you type', (
      tester,
      server,
    ) async {
      await _openEditor(tester);
      await _addRule(tester, 'genre');
      await _type(tester, 'rule-genre-value', 'rock');
      await _previewSettles(tester);
      expect(_preview(tester), '12 tracks match');
      expect(server.previewBody(server.previews.length - 1), {
        'rules': {'genre': 'rock'},
      });
    });

    _serverTest('asks once for a burst of typing, not once per letter', (
      tester,
      server,
    ) async {
      await _openEditor(tester);
      await _addRule(tester, 'genre');
      final before = server.previews.length;
      for (final text in ['r', 'ro', 'roc', 'rock']) {
        await _type(tester, 'rule-genre-value', text);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await _previewSettles(tester);
      expect(server.previews.length - before, 1);
    });

    _serverTest('a rule with no value yet is not sent', (tester, server) async {
      await _openEditor(tester);
      await _addRule(tester, 'artist');
      await _addRule(tester, 'min_plays');
      await _previewSettles(tester);
      expect(server.previewBody(server.previews.length - 1), {
        'rules': <String, dynamic>{},
      });
    });

    _serverTest('numbers take digits only', (tester, server) async {
      await _openEditor(tester);
      await _addRule(tester, 'played_within_days');
      await _type(tester, 'rule-played_within_days-value', '1a2-');
      expect(
        tester
            .widget<TextField>(
              find.byKey(const Key('rule-played_within_days-value')),
            )
            .controller!
            .text,
        '12',
      );
      await _previewSettles(tester);
      expect(server.previewBody(server.previews.length - 1), {
        'rules': {'played_within_days': 12},
      });
    });

    _serverTest('played at most 0 is sent: it means never played', (
      tester,
      server,
    ) async {
      await _openEditor(tester);
      await _addRule(tester, 'max_plays');
      await _type(tester, 'rule-max_plays-value', '0');
      await _previewSettles(tester);
      expect(server.previewBody(server.previews.length - 1), {
        'rules': {'max_plays': 0},
      });
      expect(find.textContaining('0 means never played'), findsOneWidget);
    });

    _serverTest('the liked rule is a switch, on once added', (
      tester,
      server,
    ) async {
      await _openEditor(tester);
      await _addRule(tester, 'liked');
      expect(
        tester.widget<Switch>(find.byKey(const Key('rule-liked-value'))).value,
        isTrue,
      );
      await _previewSettles(tester);
      expect(_preview(tester), '3 tracks match');
      expect(server.previewBody(server.previews.length - 1), {
        'rules': {'liked': true},
      });
    });

    _serverTest('a decade is picked from a list', (tester, server) async {
      await _openEditor(tester);
      await _addRule(tester, 'decade');
      await tester.tap(find.byKey(const Key('rule-decade-value')));
      await _settleRoute(tester);
      await tester.tap(find.text('1990s').last);
      await _settleRoute(tester);
      await _previewSettles(tester);
      expect(server.previewBody(server.previews.length - 1), {
        'rules': {'decade': 1990},
      });
    });

    _serverTest('removing a rule takes it out of the count', (
      tester,
      server,
    ) async {
      await _openEditor(tester);
      await _addRule(tester, 'genre');
      await _type(tester, 'rule-genre-value', 'rock');
      await _previewSettles(tester);
      expect(_preview(tester), '12 tracks match');
      await tester.tap(find.byKey(const Key('rule-genre-remove')));
      await tester.pump();
      expect(find.byKey(const Key('rule-genre')), findsNothing);
      await _previewSettles(tester);
      expect(_preview(tester), '100 tracks match');
    });

    _serverTest('limit and order go into the rules', (tester, server) async {
      await _openEditor(tester);
      await _type(tester, 'smart-limit', '25');
      await tester.tap(find.text('Random'));
      await tester.pump();
      await _previewSettles(tester);
      expect(server.previewBody(server.previews.length - 1), {
        'rules': {'limit': 25, 'order': 'random'},
      });
      expect(_preview(tester), '25 tracks match');
    });

    _serverTest('choosing Default again takes the order out', (
      tester,
      server,
    ) async {
      await _openEditor(tester);
      await tester.tap(find.text('Most played'));
      await tester.pump();
      await tester.tap(find.text('Default'));
      await tester.pump();
      await _previewSettles(tester);
      expect(server.previewBody(server.previews.length - 1), {
        'rules': <String, dynamic>{},
      });
    });

    _serverTest('says "1 track matches" and "No tracks match"', (
      tester,
      server,
    ) async {
      await _openEditor(tester);
      server.previewCount = (_) => 1;
      await _addRule(tester, 'artist');
      await _type(tester, 'rule-artist-value', 'x');
      await _previewSettles(tester);
      expect(_preview(tester), '1 track matches');
      server.previewCount = (_) => 0;
      await _type(tester, 'rule-artist-value', 'xy');
      await _previewSettles(tester);
      expect(_preview(tester), 'No tracks match');
    });

    _serverTest('a refused rule shows the reason where the count was', (
      tester,
      server,
    ) async {
      await _openEditor(tester);
      await _type(tester, 'smart-limit', '9999');
      await _previewSettles(tester);
      expect(_preview(tester), 'The limit rule must be between 0 and 5000.');
      final text = tester.widget<Text>(find.byKey(const Key('smart-preview')));
      expect(text.style!.color, _c.danger);
    });

    _serverTest('an answer to an older edit never replaces a newer one', (
      tester,
      server,
    ) async {
      await _openEditor(tester);
      await _addRule(tester, 'genre');
      server.holdPreviews = true;
      await _type(tester, 'rule-genre-value', 'rock');
      await tester.pump(const Duration(milliseconds: 500));
      await _type(tester, 'rule-genre-value', 'jazz');
      await tester.pump(const Duration(milliseconds: 500));
      expect(server.held, hasLength(2));
      // The newer answer arrives first, then the older one.
      server.held[1].complete(jsonResponse({'count': 7}));
      await settleScreen(tester);
      server.held[0].complete(jsonResponse({'count': 99}));
      await settleScreen(tester);
      expect(_preview(tester), '7 tracks match');
    });

    _serverTest('Save posts the name and the rules, then closes with it', (
      tester,
      server,
    ) async {
      await _openEditor(tester);
      await _type(tester, 'smart-name', '  Rock for the road  ');
      await _addRule(tester, 'genre');
      await _type(tester, 'rule-genre-value', 'rock');
      await _type(tester, 'smart-limit', '40');
      await tester.tap(find.text('Most played'));
      await tester.pump();
      await tester.tap(find.byKey(const Key('smart-save')));
      await _settleRoute(tester);
      expect(jsonDecode(server.bodies['POST /api/v1/smart-playlists']!), {
        'name': 'Rock for the road',
        'rules': {'genre': 'rock', 'order': 'most_played', 'limit': 40},
      });
    });

    _serverTest('Save returns the playlist it made', (tester, server) async {
      setPhone(tester);
      PlaylistModel? result;
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () async {
                    result = await Navigator.push<PlaylistModel>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const SmartPlaylistEditor(),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await _settleRoute(tester);
      await _type(tester, 'smart-name', 'Fresh');
      await tester.tap(find.byKey(const Key('smart-save')));
      await _settleRoute(tester);
      expect(result, isNotNull);
      expect(result!.id, 20);
      expect(result!.smart, isTrue);
    });

    _serverTest('a refused save keeps the editor open and says why', (
      tester,
      server,
    ) async {
      server.override = (req) async {
        if (req.method == 'POST' && req.url.path == '/api/v1/smart-playlists') {
          return jsonResponse({
            'error': {
              'code': 'playlist_exists',
              'message': 'You already have a playlist with that name.',
            },
          }, 409);
        }
        if (req.url.path.endsWith('/preview')) {
          return jsonResponse({'count': 100});
        }
        return http.Response('not found', 404);
      };
      await _openEditor(tester);
      await _type(tester, 'smart-name', 'Gym');
      await tester.tap(find.byKey(const Key('smart-save')));
      await _settleRoute(tester);
      expect(find.byType(SmartPlaylistEditor), findsOneWidget);
      expect(
        find.text('You already have a playlist with that name.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('smart-save')))
            .onPressed,
        isNotNull,
        reason: 'it can be tried again',
      );
    });

    _serverTest('a second tap on Save while it saves sends one request', (
      tester,
      server,
    ) async {
      final gate = Completer<http.Response>();
      server.override = (req) async {
        if (req.method == 'POST' && req.url.path == '/api/v1/smart-playlists') {
          return gate.future;
        }
        if (req.url.path.endsWith('/preview')) {
          return jsonResponse({'count': 100});
        }
        return http.Response('not found', 404);
      };
      await _openEditor(tester);
      await _type(tester, 'smart-name', 'Once');
      await tester.tap(find.byKey(const Key('smart-save')));
      await tester.pump();
      await tester.tap(
        find.byKey(const Key('smart-save')),
        warnIfMissed: false,
      );
      await tester.pump();
      gate.complete(jsonResponse(_mine(20, 'Once', 1, {}), 201));
      await settleScreen(tester);
      expect(
        server.log.where((l) => l == 'POST /api/v1/smart-playlists'),
        hasLength(1),
      );
    });

    _serverTest('editing fills in the rules and saves with PATCH', (
      tester,
      server,
    ) async {
      await _openEditor(tester, playlist: _mineModel);
      expect(find.text('Edit smart playlist'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('smart-name')))
            .controller!
            .text,
        '90s rock',
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('rule-genre-value')))
            .controller!
            .text,
        'rock',
      );
      expect(find.byKey(const Key('rule-decade')), findsOneWidget);
      await _previewSettles(tester);
      expect(_preview(tester), '12 tracks match');

      await _type(tester, 'rule-genre-value', 'metal');
      await _type(tester, 'smart-name', '90s metal');
      await tester.tap(find.byKey(const Key('smart-save')));
      await _settleRoute(tester);
      expect(jsonDecode(server.bodies['PATCH /api/v1/smart-playlists/8']!), {
        'name': '90s metal',
        'rules': {'genre': 'metal', 'decade': 1990},
      });
    });

    _serverTest('editing shows the saved order and limit', (
      tester,
      server,
    ) async {
      await _openEditor(
        tester,
        playlist: const PlaylistModel(
          id: 9,
          name: 'Top',
          trackCount: 3,
          smart: true,
          rules: SmartRules(
            order: SmartRules.orderMostPlayed,
            limit: 30,
            minPlays: 1,
          ),
        ),
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('smart-limit')))
            .controller!
            .text,
        '30',
      );
      expect(
        tester
            .widget<TempoChip>(find.widgetWithText(TempoChip, 'Most played'))
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<TempoChip>(find.widgetWithText(TempoChip, 'Default'))
            .selected,
        isFalse,
      );
      expect(find.byKey(const Key('rule-min_plays')), findsOneWidget);
    });

    _serverTest('fits at twice the text size without overflow', (
      tester,
      server,
    ) async {
      await _openEditor(tester, playlist: _mineModel, scale: 2);
      expect(tester.takeException(), isNull);
      await _addRule(tester, 'played_within_days');
      expect(tester.takeException(), isNull);
    });
  });
}
