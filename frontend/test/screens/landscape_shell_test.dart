import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/main.dart';
import 'package:tempo/src/widgets/nav_bar.dart';

import '../support/library_server.dart';
import '../support/screen_harness.dart';

/// The app shell on a phone turned on its side: the mini player and the tab
/// bar share one slim row, so the short screen keeps its height for the page.
/// Portrait keeps the mini player stacked above the full-width tab bar.
void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  final respond =
      (LibraryServer()
            ..albums = libraryAlbums(4)
            ..artists = libraryArtists(4))
          .call;

  FakeHandler playing() =>
      FakeHandler()..nowPlaying(track(1, title: 'Song 1', artist: 'Artist 1'));

  Future<void> open(
    WidgetTester tester, {
    required double width,
    required double height,
    double textScale = 1,
  }) async {
    SharedPreferences.setMockInitialValues({});
    setPhone(tester, width: width, height: height, textScale: textScale);
    await tester.pumpWidget(host(const HomeScreen(), handler: playing()));
    await settleScreen(tester);
  }

  Rect mini(WidgetTester tester) =>
      tester.getRect(find.byKey(const Key('mini-card')));
  Rect nav(WidgetTester tester) => tester.getRect(find.byType(TempoNavBar));

  for (final (w, h) in [(800.0, 360.0), (915.0, 412.0)]) {
    clientTestWidgets('landscape ${w}x$h: mini player and tabs share a row', (
      tester,
    ) async {
      await open(tester, width: w, height: h);
      expect(tester.takeException(), isNull);
      final m = mini(tester);
      final n = nav(tester);
      // Side by side, centred on the same line, the mini player first.
      expect(m.right, lessThanOrEqualTo(n.left));
      expect((m.center.dy - n.center.dy).abs(), lessThan(8));
      // The chrome takes under a quarter of the short height.
      expect(h - m.top, lessThan(h / 4));
      // Every tab stays reachable.
      for (final icon in [
        Icons.search_rounded,
        Icons.auto_awesome_outlined,
        Icons.queue_music_outlined,
        Icons.settings_outlined,
      ]) {
        expect(find.byIcon(icon).hitTestable(), findsOneWidget);
      }
    }, respond: respond);
  }

  clientTestWidgets('landscape at the largest font: no overflow', (
    tester,
  ) async {
    await open(tester, width: 800, height: 360, textScale: 2);
    expect(tester.takeException(), isNull);
    // Switch to the tab with the longest label.
    await tester.tap(find.byIcon(Icons.queue_music_outlined));
    await settleScreen(tester);
    expect(tester.takeException(), isNull);
  }, respond: respond);

  clientTestWidgets('portrait: mini player stacked above the full-width tabs', (
    tester,
  ) async {
    await open(tester, width: 360, height: 800);
    final m = mini(tester);
    final n = nav(tester);
    expect(m, const Rect.fromLTWH(12, 660, 336, 68));
    expect(n, const Rect.fromLTWH(0, 732, 360, 64));
  }, respond: respond);
}
