import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/views/album_detail.dart';

import '../support/screen_harness.dart';

/// Screenshots of the Album page, for review next to the layout board. They
/// only run when TEMPO_SHOTS_DIR names a folder, so the normal suite never
/// writes files:
///
///   TEMPO_SHOTS_DIR=/path/to/folder flutter test test/screens/album_shots_test.dart
///
/// The album is Kadal from the owner's library; covers are the test
/// stand-ins, not real artwork.
void main() {
  final dir = Platform.environment['TEMPO_SHOTS_DIR'];
  final boundary = GlobalKey();

  const kadal = 'Kadal (Original Motion Picture Soundtrack)';
  const rahman = 'A. R. Rahman';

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

  List<Map<String, dynamic>> songs() => [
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

  Map<String, dynamic> album(String title, int year, int id) => {
    'album': title,
    'artist': rahman,
    'track_count': 4,
    'year': year,
    'first_track_id': id,
  };

  Map<String, Object?> server({bool others = true}) => {
    '/albums/tracks': songs(),
    '/albums': [
      album(kadal, 2012, 1),
      if (others) ...[
        album('O Kadhal Kanmani', 2015, 20),
        album('Silunu Oru Kadhal', 2006, 30),
        album('Vinnaithaandi Varuvaayaa', 2010, 40),
        album('Bigil', 2019, 50),
        album('Raavanan', 2010, 60),
        album('Maryan', 2013, 70),
      ],
    ],
    '/artists': [
      {'artist': rahman, 'track_count': 80},
    ],
  };

  void capture(
    String name,
    Future<void> Function(WidgetTester) body, {
    bool others = true,
  }) {
    clientTestWidgets(name, (tester) async {
      await body(tester);
      await shot(tester, name);
    }, respond: routes(server(others: others)));
  }

  Future<void> show(
    WidgetTester tester, {
    double width = 390,
    double height = 844,
    FakeHandler? handler,
    int? year = 2012,
    double textScale = 1,
  }) async {
    setPhone(tester, width: width, height: height, textScale: textScale);
    await tester.pumpWidget(
      host(
        RepaintBoundary(
          key: boundary,
          child: AlbumDetailView(album: kadal, artist: rahman, year: year),
        ),
        handler: handler,
      ),
    );
    await settleScreen(tester);
  }

  testWidgets(
    'album screenshots are written when TEMPO_SHOTS_DIR is set',
    (tester) async {},
    skip: dir == null,
  );

  if (dir == null) return;

  capture('album-top', (tester) async {
    await show(tester);
  });

  capture('album-whole-page', (tester) async {
    await show(tester, height: 1500);
  });

  capture('album-playing', (tester) async {
    final handler = FakeHandler();
    await show(tester, height: 1500, handler: handler);
    handler.nowPlaying(
      TrackModel.tryParse(songs()[2])!,
      queue: [for (final j in songs()) TrackModel.tryParse(j)!],
    );
    await settleScreen(tester);
  });

  capture('album-no-other-albums', (tester) async {
    await show(tester, height: 1000);
  }, others: false);

  capture('album-no-year', (tester) async {
    await show(tester, height: 1000, year: 0);
  });

  capture('album-large-text', (tester) async {
    await show(tester, height: 1800, textScale: 1.6);
  });
}
