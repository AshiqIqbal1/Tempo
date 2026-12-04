import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/cover.dart';
import 'package:frontend/src/widgets/queue_view.dart';
import 'package:frontend/src/widgets/track_row.dart';

import '../support/screen_harness.dart';

/// S10 Queue. On this branch the list is the handler's `upcomingEntries`;
/// the shuffle note and Clear need the queue fix and are not drawn.
FakeHandler _queue({int playing = 1, int of = 6, bool long = false}) {
  final tracks = [
    for (var i = 1; i <= of; i++)
      track(
        i,
        title: long ? Edge.longTitle : 'Song $i',
        artist: long ? Edge.longArtist : 'Artist $i',
        accent: '#3FD6D3',
      ),
  ];
  return FakeHandler()..nowPlaying(tracks[playing - 1], queue: tracks);
}

Future<void> _open(
  WidgetTester tester, {
  FakeHandler? handler,
  double textScale = 1.0,
  double height = 800,
  bool failingCovers = false,
}) async {
  setPhone(tester, height: height, textScale: textScale);
  Widget home = const Align(
    alignment: Alignment.bottomCenter,
    child: QueueSheet(),
  );
  if (failingCovers) {
    home = CoverImages(
      resolver: (_) => TestCovers.resolve('http://x/missing'),
      child: home,
    );
  }
  await tester.pumpWidget(host(home, handler: handler ?? _queue()));
  await settleScreen(tester, rounds: 2);
}

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  group('the sheet', () {
    testWidgets(
      'is 70 percent of the screen with a 28 dp top, surface colour',
      (tester) async {
        await _open(tester);
        final sheet = find.byKey(const Key('queue-sheet'));
        expect(tester.getSize(sheet).height, closeTo(800 * 0.7, 1));
        final deco =
            tester.widget<DecoratedBox>(sheet).decoration as BoxDecoration;
        expect(deco.color, TempoTokens.colors.surface1);
        expect(deco.borderRadius, TempoTokens.radius.sheetTop);
      },
    );

    testWidgets('has a 36 x 4 handle', (tester) async {
      await _open(tester);
      expect(
        tester.getSize(find.byKey(const Key('sheet-handle'))),
        const Size(36, 4),
      );
    });

    testWidgets('title and how many are upcoming', (tester) async {
      await _open(tester);
      expect(find.text('Queue'), findsOneWidget);
      expect(find.text('5 upcoming'), findsOneWidget);
    });

    testWidgets('one upcoming song is singular', (tester) async {
      await _open(tester, handler: _queue(playing: 1, of: 2));
      expect(find.text('1 upcoming'), findsOneWidget);
    });

    testWidgets('no blur, no Clear, no shuffle claim', (tester) async {
      await _open(tester);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.text('Clear'), findsNothing);
      expect(find.textContaining('Shuffle is on'), findsNothing);
    });
  });

  group('now playing and next up', () {
    testWidgets('the playing song is tinted by the accent and shows bars', (
      tester,
    ) async {
      await _open(tester);
      expect(find.text('NOW PLAYING'), findsOneWidget);
      final now = find.byKey(const Key('queue-now-playing'));
      expect(
        find.descendant(of: now, matching: find.byType(NowPlayingBars)),
        findsOneWidget,
      );
      final deco = tester.widget<DecoratedBox>(
        find.descendant(of: now, matching: find.byType(DecoratedBox)).first,
      );
      expect(
        (deco.decoration as BoxDecoration).color,
        Color.alphaBlend(
          const Color(0xFF3FD6D3).withValues(alpha: TempoTokens.wash.tintSoft),
          TempoTokens.colors.surface1,
        ),
      );
      expect(
        (deco.decoration as BoxDecoration).borderRadius,
        TempoTokens.radius.cardAll,
      );
    });

    testWidgets('upcoming songs are cover rows with a drag handle', (
      tester,
    ) async {
      await _open(tester);
      expect(find.text('NEXT UP'), findsOneWidget);
      final row = find.widgetWithText(TrackRow, 'Song 2');
      expect(tester.getSize(row).height, greaterThanOrEqualTo(68));
      expect(
        find.descendant(
          of: row,
          matching: find.byIcon(Icons.drag_indicator_rounded),
        ),
        findsOneWidget,
      );
    });

    testWidgets('tapping an upcoming song jumps to it and closes the sheet', (
      tester,
    ) async {
      final h = _queue();
      setPhone(tester);
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => const QueueSheet(),
                ),
                child: const Text('open'),
              ),
            ),
          ),
          handler: h,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Song 3'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(h.fakeIndex, 2);
      expect(find.byType(QueueSheet), findsNothing);
    });

    testWidgets('swiping a song away removes it from the queue', (
      tester,
    ) async {
      final h = _queue();
      await _open(tester, handler: h);
      await tester.drag(find.text('Song 4'), const Offset(-500, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(h.removed, 3);
    });

    testWidgets('a second swipe removes the song it was made on', (
      tester,
    ) async {
      final h = _queue();
      await _open(tester, handler: h);
      await tester.drag(find.text('Song 3'), const Offset(-500, 0));
      await tester.pumpAndSettle();
      await tester.drag(find.text('Song 4'), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(
        [for (final t in h.fakeTracks) t.title],
        ['Song 1', 'Song 2', 'Song 5', 'Song 6'],
      );
      expect(find.text('3 upcoming'), findsOneWidget);
    });

    testWidgets(
      'mid swipe the row shows a Remove action on the danger colour',
      (tester) async {
        await _open(tester);
        final gesture = await tester.startGesture(
          tester.getCenter(find.text('Song 2')),
        );
        // The first move only passes the touch slop; the second is the drag.
        await gesture.moveBy(const Offset(-40, 0));
        await gesture.moveBy(const Offset(-150, 0));
        await tester.pump();
        expect(find.text('Remove'), findsOneWidget);
        final bg = tester.widget<ColoredBox>(
          find.byKey(const Key('queue-remove-bg')),
        );
        expect(bg.color, TempoTokens.colors.danger);
        await gesture.up();
      },
    );

    testWidgets('the playing row itself cannot be swiped away', (tester) async {
      final h = _queue();
      await _open(tester, handler: h);
      await tester.drag(
        find.byKey(const Key('queue-now-playing')),
        const Offset(-500, 0),
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(h.removed, -1);
    });

    testWidgets('nothing up next says so', (tester) async {
      await _open(tester, handler: _queue(playing: 3, of: 3));
      expect(find.text('0 upcoming'), findsOneWidget);
      expect(find.text('Nothing up next'), findsOneWidget);
    });
  });

  group('long and international text, covers that fail', () {
    for (final scale in [1.0, 1.3]) {
      testWidgets('long titles at ${scale}x do not overflow', (tester) async {
        await _open(tester, handler: _queue(long: true), textScale: scale);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('right to left and emoji titles lay out', (tester) async {
      final tracks = [
        track(1, title: Edge.arabic, artist: Edge.hebrew),
        track(2, title: Edge.japanese, artist: Edge.emoji),
        track(3, title: Edge.emoji, artist: Edge.arabic),
      ];
      final h = FakeHandler()..nowPlaying(tracks[0], queue: tracks);
      await _open(tester, handler: h, textScale: 1.3);
      expect(tester.takeException(), isNull);
    });

    testWidgets('missing covers keep the accent tile', (tester) async {
      await _open(tester, failingCovers: true);
      await settleScreen(tester);
      expect(find.byKey(const Key('cover-placeholder')), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a short screen at 1.3x scrolls', (tester) async {
      await _open(tester, height: 480, textScale: 1.3, handler: _queue(of: 12));
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(Scrollable).last, const Offset(0, -300));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}
