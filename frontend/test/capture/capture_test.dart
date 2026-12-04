import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/views/appearance.dart';
import 'package:frontend/src/views/artist_detail.dart';
import 'package:frontend/src/views/library.dart';
import 'package:frontend/src/views/settings.dart';
import 'package:frontend/src/widgets/equalizer.dart';
import 'package:frontend/src/widgets/full_player.dart';
import 'package:frontend/src/widgets/mini_player.dart';
import 'package:frontend/src/widgets/queue_view.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/screen_harness.dart';

/// Writes a PNG of each restyled screen. Skipped unless TEMPO_CAPTURE_DIR is
/// set, because pixels differ by platform and are not compared in CI:
///   TEMPO_CAPTURE_DIR=/some/dir flutter test test/capture
final _dir = Platform.environment['TEMPO_CAPTURE_DIR'];

Future<http.Response> _server(http.Request r) async {
  switch (r.url.path) {
    case '/tracks/shuffle':
      return jsonResponse(manyTracks(40));
    case '/artists':
      return jsonResponse([
        for (var i = 1; i <= 8; i++)
          {'artist': 'Artist $i', 'track_count': i + 4},
      ]);
    case '/albums':
      return jsonResponse([
        for (var i = 1; i <= 8; i++)
          {'album': 'Album $i', 'artist': 'Artist $i', 'track_count': 9},
      ]);
    case '/artists/tracks':
      return jsonResponse(manyTracks(6));
    case '/playlists':
      return jsonResponse([]);
  }
  return http.Response('not found', 404);
}

FakeHandler _playing() {
  final q = [
    for (var i = 1; i <= 6; i++)
      track(
        i,
        title: 'Song $i',
        artist: 'Artist $i',
        album: 'Album $i',
        accent: [
          '#3FD6D3',
          '#FF8A3D',
          '#B06CFF',
          '#4CD964',
          '#FF5A8A',
          '#FFD23F',
        ][i - 1],
      ),
  ];
  return FakeHandler()..nowPlaying(q[0], queue: q);
}

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const Key('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_dir/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void _capture(
  String name,
  Widget Function() screen, {
  bool mini = false,
  Map<String, Object> prefs = const {},
}) {
  clientTestWidgets('capture $name', (tester) async {
    SharedPreferences.setMockInitialValues(prefs);
    setPhone(tester);
    final h = _playing();
    await tester.pumpWidget(
      RepaintBoundary(
        key: const Key('shot'),
        child: host(
          Scaffold(
            body: screen(),
            bottomNavigationBar: mini
                ? const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [MiniPlayer()],
                  )
                : null,
          ),
          handler: h,
        ),
      ),
    );
    await settleScreen(tester);
    h.markPlaying(true);
    await tester.pump(const Duration(seconds: 1));
    await _shot(tester, name);
  }, respond: _server);
}

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
    // Real icons instead of boxes, when the SDK has the font.
    final icons = File(
      '${Platform.environment['FLUTTER_ROOT'] ?? '/opt/homebrew/share/flutter'}'
      '/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
      await loader.load();
    }
  });
  if (_dir == null) {
    test('captures are skipped without TEMPO_CAPTURE_DIR', () {}, skip: true);
    return;
  }
  _capture('S01-library', () => const Library(), mini: true);
  _capture(
    'S04-artist',
    () => const ArtistDetailView(artist: 'Artist 1', trackCount: 6),
    mini: true,
  );
  _capture('S08-player', () => const FullPlayer());
  _capture(
    'S10-queue',
    () => const Align(alignment: Alignment.bottomCenter, child: QueueSheet()),
  );
  _capture(
    'S11-equalizer',
    () =>
        const Align(alignment: Alignment.bottomCenter, child: EqualizerSheet()),
    prefs: {'eq_enabled': true, 'eq_preset': 'Bass Boost'},
  );
  _capture('S12-settings', () => const SettingsView(), mini: true);
  _capture('E4-appearance', () => const AppearancePage());
}
