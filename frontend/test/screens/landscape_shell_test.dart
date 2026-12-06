import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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
    EdgeInsets insets = EdgeInsets.zero,
  }) async {
    SharedPreferences.setMockInitialValues({});
    setPhone(tester, width: width, height: height, textScale: textScale);
    final dpr = tester.view.devicePixelRatio;
    tester.view.padding = FakeViewPadding(
      left: insets.left * dpr,
      top: insets.top * dpr,
      right: insets.right * dpr,
      bottom: insets.bottom * dpr,
    );
    addTearDown(tester.view.resetPadding);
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

  // A status bar, a camera cutout on the left and the gesture bar.
  const cutout = EdgeInsets.fromLTRB(32, 24, 0, 16);

  for (final scale in [1.0, 1.3]) {
    clientTestWidgets('landscape, font x$scale: each tab label shows whole', (
      tester,
    ) async {
      await open(
        tester,
        width: 800,
        height: 360,
        textScale: scale,
        insets: cutout,
      );
      for (final icon in [
        Icons.library_music_outlined,
        Icons.search_rounded,
        Icons.auto_awesome_outlined,
        Icons.queue_music_outlined,
        Icons.settings_outlined,
      ]) {
        final tab = find.byIcon(icon);
        if (tab.evaluate().isNotEmpty) {
          await tester.tap(tab);
          await settleScreen(tester);
        }
        final label = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.descendant(
              of: find.byKey(const Key('nav-selected-pill')),
              matching: find.byType(Text),
            ),
            matching: find.byType(RichText),
          ),
        );
        expect(
          label.didExceedMaxLines,
          isFalse,
          reason: label.text.toPlainText(),
        );
      }
      expect(tester.takeException(), isNull);
    }, respond: respond);
  }

  clientTestWidgets('landscape: Library stays clear of a camera cutout', (
    tester,
  ) async {
    await open(tester, width: 800, height: 360, insets: cutout);
    final hero = tester.getRect(find.byKey(const Key('library-hero')));
    expect(hero.left, greaterThanOrEqualTo(cutout.left));
  }, respond: respond);

  clientTestWidgets('landscape: Settings cards are centred, capped, clear '
      'of a camera cutout', (tester) async {
    await open(tester, width: 915, height: 412, insets: cutout);
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await settleScreen(tester);
    expect(tester.takeException(), isNull);
    final card = tester.getRect(
      find.byKey(const Key('settings-group-Playback')),
    );
    expect(card.width, lessThanOrEqualTo(600));
    expect(card.left, greaterThanOrEqualTo(cutout.left));
    // Centred in the space right of the cutout.
    final middle = cutout.left + (915 - cutout.left) / 2;
    expect((card.center.dx - middle).abs(), lessThan(1));
  }, respond: respond);

  clientTestWidgets('portrait: Settings cards span the phone', (tester) async {
    await open(tester, width: 360, height: 800);
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await settleScreen(tester);
    final card = tester.getRect(
      find.byKey(const Key('settings-group-Playback')),
    );
    expect(card.left, 16);
    expect(card.width, 328);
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
