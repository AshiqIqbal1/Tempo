import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/views/songs.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:frontend/src/widgets/state_view.dart';
import 'package:frontend/src/widgets/track_row.dart';

import '../support/library_server.dart';
import '../support/screen_harness.dart';

/// The Songs list, opened from the Browse row. It keeps the Shuffle button
/// and holds the mixes (Daily Mix, Discovery, Long Play) that left the
/// Library, and pages through the whole library 100 tracks at a time.
void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  Future<void> openSongs(
    WidgetTester tester,
    LibraryServer server, {
    FakeHandler? handler,
    double textScale = 1,
  }) async {
    setPhone(tester, textScale: textScale);
    await tester.pumpWidget(host(const SongsBrowser(), handler: handler));
    await settleScreen(tester);
  }

  Future<void> scrollTo(WidgetTester tester, Finder target) =>
      tester.scrollUntilVisible(
        target,
        300,
        scrollable: find.byType(Scrollable).first,
      );

  void songsTest(
    String name,
    Future<void> Function(WidgetTester tester, LibraryServer server) body, {
    LibraryServer? server,
  }) {
    final s = server ?? LibraryServer();
    clientTestWidgets(name, (tester) => body(tester, s), respond: s.call);
  }

  songsTest('has Shuffle and the three mixes, above the song list', (
    tester,
    server,
  ) async {
    server.tracks = manyTracks(5);
    await openSongs(tester, server);
    expect(find.text('Songs'), findsOneWidget);
    expect(find.widgetWithText(PillButton, 'Shuffle'), findsOneWidget);
    expect(find.text('Daily Mix'), findsOneWidget);
    expect(find.text('Discovery'), findsOneWidget);
    expect(find.text('Long Play'), findsOneWidget);
    final mixes = tester.getTopLeft(find.text('Daily Mix')).dy;
    final firstSong = tester.getTopLeft(find.text('Track 1')).dy;
    expect(mixes, lessThan(firstSong));
  });

  songsTest('the subtitle counts the songs once the last page is in', (
    tester,
    server,
  ) async {
    server.tracks = manyTracks(40);
    await openSongs(tester, server);
    expect(find.text('40 tracks'), findsOneWidget);
  });

  songsTest('Shuffle asks for 500 shuffled tracks and queues them', (
    tester,
    server,
  ) async {
    final handler = FakeHandler();
    await openSongs(tester, server, handler: handler);
    await scrollTo(tester, find.widgetWithText(PillButton, 'Shuffle'));
    await tester.tap(find.widgetWithText(PillButton, 'Shuffle'));
    await settleScreen(tester);
    expect(server.shuffleLimits, contains('500'));
    expect(handler.loaded, hasLength(1));
    expect(handler.loadedIndex.single, 0);
  });

  songsTest('each mix asks the server for its own length', (
    tester,
    server,
  ) async {
    final handler = FakeHandler();
    await openSongs(tester, server, handler: handler);
    for (final name in ['Daily Mix', 'Discovery', 'Long Play']) {
      await tester.ensureVisible(find.text(name));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text(name));
      await settleScreen(tester);
    }
    expect(server.shuffleLimits, containsAll(['30', '100', '50']));
    expect(handler.loaded, hasLength(3));
  });

  songsTest('a tap queues a window of 25 each side of the song', (
    tester,
    server,
  ) async {
    final handler = FakeHandler();
    await openSongs(tester, server, handler: handler);
    await scrollTo(tester, find.text('Track 4'));
    await tester.tap(find.text('Track 4'));
    await tester.pump();
    expect(handler.loaded, hasLength(1));
    // 40 tracks, index 3: start 0, end 29.
    expect(handler.loaded.single, hasLength(29));
    expect(handler.loadedIndex.single, 3);
  });

  songsTest('the song that is playing shows the bars in its row', (
    tester,
    server,
  ) async {
    final handler = FakeHandler()..nowPlaying(track(2));
    await openSongs(tester, server, handler: handler);
    await scrollTo(tester, find.widgetWithText(TrackRow, 'Track 2'));
    expect(
      find.descendant(
        of: find.widgetWithText(TrackRow, 'Track 2'),
        matching: find.byType(NowPlayingBars),
      ),
      findsOneWidget,
    );
  });

  songsTest('pages in 100s: the next page loads near the end of the list', (
    tester,
    server,
  ) async {
    server.tracks = manyTracks(250);
    await openSongs(tester, server);
    expect(server.to('/tracks').map((u) => u.queryParameters['offset']), ['0']);
    expect(
      server.to('/tracks').first.queryParameters['limit'],
      '100',
      reason: 'the first page is 100 songs',
    );
    for (var i = 0; i < 30; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -800));
      await tester.pump();
      await settleScreen(tester, rounds: 2);
    }
    final offsets = server
        .to('/tracks')
        .map((u) => u.queryParameters['offset']);
    expect(offsets, containsAllInOrder(['0', '100', '200']));
    // The third page is the last one (50 songs), so nothing asks past it.
    expect(offsets, isNot(contains('300')));
    expect(tester.takeException(), isNull);
  });

  songsTest('no songs yet says so', (tester, server) async {
    server.tracks = [];
    await openSongs(tester, server);
    expect(find.byType(TempoStateView), findsOneWidget);
    expect(find.text('No songs yet'), findsOneWidget);
  });

  songsTest('a first page that fails shows Retry, and Retry loads', (
    tester,
    server,
  ) async {
    server.failingPaths.add('/tracks');
    await openSongs(tester, server);
    expect(find.text('Could not load songs'), findsOneWidget);
    server.failingPaths.clear();
    await tester.tap(find.text('Retry'));
    await settleScreen(tester);
    expect(find.text('Could not load songs'), findsNothing);
    expect(find.text('Track 1'), findsOneWidget);
  });

  songsTest('long titles stay on one line at 1.3x', (tester, server) async {
    server.tracks = [
      trackJson(1, title: Edge.longTitle, artist: Edge.longArtist),
    ];
    await openSongs(tester, server, textScale: 1.3);
    final title = tester.widget<Text>(find.text(Edge.longTitle));
    expect(title.maxLines, 1);
    expect(title.overflow, TextOverflow.ellipsis);
    expect(tester.takeException(), isNull);
  });
}
