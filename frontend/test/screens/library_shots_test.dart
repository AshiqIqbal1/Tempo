import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:frontend/src/views/artist_detail.dart';
import 'package:frontend/src/views/library.dart';
import 'package:frontend/src/views/playlists.dart';
import 'package:frontend/src/views/settings.dart';
import 'package:frontend/src/views/songs.dart';
import 'package:frontend/main.dart';
import 'package:frontend/src/widgets/equalizer.dart';
import 'package:frontend/src/widgets/full_player.dart';
import 'package:frontend/src/widgets/queue_view.dart';

import '../support/library_server.dart';
import '../support/screen_harness.dart';

/// Screenshots of the Library and the screens around it, for review next to
/// the mockups. They only run when TEMPO_SHOTS_DIR names a folder, so the
/// normal suite never writes files:
///
///   TEMPO_SHOTS_DIR=/path/to/folder flutter test test/screens/library_shots_test.dart
///
/// Covers are the test stand-ins, not real artwork.
void main() {
  final dir = Platform.environment['TEMPO_SHOTS_DIR'];
  final boundary = GlobalKey();

  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  Future<void> shot(WidgetTester tester, String name) async {
    await tester.runAsync(() async {
      final render = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(boundary),
      );
      final image = await render.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$dir/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  Future<void> show(
    WidgetTester tester,
    Widget page, {
    LibraryServer? server,
    FakeHandler? handler,
    double height = 800,
  }) async {
    setPhone(tester, height: height);
    await tester.pumpWidget(
      host(
        RepaintBoundary(key: boundary, child: page),
        handler: handler,
      ),
    );
    await settleScreen(tester);
  }

  LibraryServer rich() =>
      LibraryServer(
          tracks: manyTracks(40),
          albums: libraryAlbums(1200),
          artists: libraryArtists(47),
        )
        ..playlists = [
          {'id': 1, 'name': 'Road Trip', 'track_count': 12},
          {'id': 2, 'name': 'Late Night', 'track_count': 8},
        ];

  void capture(String name, Future<void> Function(WidgetTester) body) {
    final server = rich();
    clientTestWidgets(name, (tester) async {
      await body(tester);
      await shot(tester, name);
    }, respond: server.call);
  }

  testWidgets(
    'library screenshots are written when TEMPO_SHOTS_DIR is set',
    (tester) async {},
    skip: dir == null,
  );

  if (dir == null) return;

  capture('library-shell-playing', (tester) async {
    final handler = FakeHandler()
      ..nowPlaying(track(7, title: 'Midnight Embers', artist: 'Kaito Mori'));
    await show(tester, const HomeScreen(), handler: handler, height: 800);
    handler.markPlaying(true);
    await tester.pump();
    await tester.pump();
  });

  capture('library-shell-idle', (tester) async {
    await show(tester, const HomeScreen());
  });

  capture('songs', (tester) async {
    await show(tester, const SongsBrowser());
  });

  capture('albums', (tester) async {
    await show(tester, const AlbumBrowser());
  });

  capture('artists', (tester) async {
    await show(tester, const ArtistBrowser());
  });

  capture('playlists-from-browse', (tester) async {
    await show(tester, const PlaylistsView(showBack: true));
  });

  // The screens the brief asks us to compare with their mockups.
  capture('S04-artist', (tester) async {
    await show(
      tester,
      const ArtistDetailView(artist: 'Kaito Mori', trackCount: 8),
    );
  });

  capture('S08-player', (tester) async {
    final handler = FakeHandler()
      ..nowPlaying(track(7, title: 'Midnight Embers', artist: 'Kaito Mori'));
    await show(tester, const FullPlayer(), handler: handler);
  });

  capture('S10-queue', (tester) async {
    final handler = FakeHandler()
      ..nowPlaying(track(7, title: 'Midnight Embers', artist: 'Kaito Mori'));
    await show(tester, const QueueSheet(), handler: handler);
  });

  capture('S11-equalizer', (tester) async {
    await show(tester, const EqualizerSheet());
  });

  capture('S12-settings', (tester) async {
    await show(tester, const Scaffold(body: SettingsView()));
  });
}
