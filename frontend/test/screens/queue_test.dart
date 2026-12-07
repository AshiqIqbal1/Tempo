import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/queue_view.dart';
import 'package:tempo/src/widgets/queue_row.dart';
import 'package:tempo/src/widgets/queue_tools.dart';
import 'package:tempo/src/widgets/track_row.dart';
import 'package:tempo/src/widgets/wash.dart';

import '../support/screen_harness.dart';

/// S10 Queue. The list is the handler's `upcomingEntries`. Every song in
/// these queues is 3 minutes long, so five upcoming songs are 15 minutes.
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
      'is 90 percent of the screen with a 28 dp top, surface colour',
      (tester) async {
        await _open(tester);
        final sheet = find.byKey(const Key('queue-sheet'));
        expect(tester.getSize(sheet).height, closeTo(800 * 0.9, 1));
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

    testWidgets('title, how many are upcoming and how long they play', (
      tester,
    ) async {
      await _open(tester);
      expect(find.text('Queue'), findsOneWidget);
      expect(find.text('5 upcoming \u00b7 15 min'), findsOneWidget);
    });

    testWidgets('one upcoming song is singular', (tester) async {
      await _open(tester, handler: _queue(playing: 1, of: 2));
      expect(find.text('1 upcoming \u00b7 3 min'), findsOneWidget);
    });

    testWidgets('the total is left out when a song has no length', (
      tester,
    ) async {
      final tracks = [
        track(1, title: 'Song 1'),
        track(2, title: 'Song 2', duration: 0),
        track(3, title: 'Song 3'),
      ];
      final h = FakeHandler()..nowPlaying(tracks[0], queue: tracks);
      await _open(tester, handler: h);
      expect(find.text('2 upcoming'), findsOneWidget);
      expect(find.textContaining(' min'), findsNothing);
    });

    testWidgets('the total also sits at the right of Next up', (tester) async {
      await _open(tester);
      expect(find.text('NEXT UP'), findsOneWidget);
      expect(find.text('15 min'), findsOneWidget);
    });

    testWidgets('the Top wash fades 34 percent of the accent over 360 dp', (
      tester,
    ) async {
      await _open(tester);
      final wash = tester.widget<AccentWash>(
        find.byKey(const Key('queue-wash')),
      );
      expect(wash.height, 360);
      expect(wash.strength, TempoTokens.wash.soft);
      expect(TempoTokens.wash.soft, 0.34);
    });

    testWidgets('shuffle, repeat and clear sit under the title', (
      tester,
    ) async {
      await _open(tester);
      final tools = find.byType(QueueTools);
      expect(tools, findsOneWidget);
      expect(
        tester.getTopLeft(tools).dy,
        greaterThan(tester.getBottomLeft(find.text('Queue')).dy),
      );
      expect(
        tester.getBottomLeft(tools).dy,
        lessThan(tester.getTopLeft(find.text('NOW PLAYING')).dy),
      );
      expect(find.text('Shuffle'), findsOneWidget);
      expect(find.text('Repeat'), findsOneWidget);
      expect(find.text('Clear'), findsOneWidget);
    });

    testWidgets('no blur', (tester) async {
      await _open(tester);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('clearing from the sheet shows the empty queue', (
      tester,
    ) async {
      final h = _queue();
      await _open(tester, handler: h);
      await tester.tap(find.byKey(const Key('queue-clear')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-clear-queue')));
      await tester.pumpAndSettle();
      expect(h.clears, 1);
      expect(find.text('Nothing up next'), findsOneWidget);
      expect(find.text('0 upcoming'), findsOneWidget);
      expect(find.byType(QueueTools), findsNothing);
    });

    testWidgets('an empty queue has no buttons to act on', (tester) async {
      await _open(tester, handler: FakeHandler());
      expect(find.byType(QueueTools), findsNothing);
      expect(find.text('Nothing up next'), findsOneWidget);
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

    testWidgets('upcoming songs show their length and a remove button', (
      tester,
    ) async {
      await _open(tester);
      expect(find.text('NEXT UP'), findsOneWidget);
      final row = find.widgetWithText(QueueRow, 'Song 2');
      expect(tester.getSize(row).height, greaterThanOrEqualTo(60));
      expect(
        find.descendant(of: row, matching: find.text('3:00')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: row,
          matching: find.byIcon(Icons.drag_indicator_rounded),
        ),
        findsNothing,
      );
      final remove = find.byKey(const Key('queue-remove-2'));
      expect(tester.getSize(remove).width, greaterThanOrEqualTo(44));
      expect(tester.getSize(remove).height, greaterThanOrEqualTo(44));
    });

    testWidgets('the remove button takes the song out of the queue', (
      tester,
    ) async {
      final h = _queue();
      await _open(tester, handler: h);
      await tester.tap(find.byKey(const Key('queue-remove-4')));
      await tester.pumpAndSettle();
      expect(h.removed, 3);
      expect(find.text('Song 4'), findsNothing);
      expect(find.text('4 upcoming \u00b7 12 min'), findsOneWidget);
    });

    testWidgets('the playing card pauses and skips without closing the sheet', (
      tester,
    ) async {
      final h = _queue();
      await _open(tester, handler: h);
      h.markPlaying(true);
      await tester.pump();
      await tester.tap(find.byKey(const Key('queue-now-pause')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('queue-now-next')));
      await tester.pump();
      expect(h.pauses, 1);
      expect(h.skipsNext, 1);
      expect(find.byType(QueueSheet), findsOneWidget);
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
      expect(find.text('3 upcoming \u00b7 9 min'), findsOneWidget);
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

    group('swipe removal keeps the sheet and the queue in step', () {
      /// The titles under Next up, in the order the sheet lists them.
      List<String> sheetTitles(WidgetTester tester) => [
        for (final w in tester.widgetList<QueueRow>(find.byType(QueueRow)))
          w.track.title,
      ];

      /// The titles the player queue holds, in queue order.
      List<String> queueTitles(FakeHandler h) => [
        for (final t in h.fakeTracks) t.title,
      ];

      Future<void> swipe(WidgetTester tester, String title) async {
        await tester.drag(find.text(title), const Offset(-500, 0));
        await tester.pumpAndSettle();
      }

      testWidgets(
        'a swipe removes the row at once and the song from the queue',
        (tester) async {
          final h = _queue();
          await _open(tester, handler: h);
          await swipe(tester, 'Song 4');
          expect(find.text('Song 4'), findsNothing);
          expect(queueTitles(h), [
            'Song 1',
            'Song 2',
            'Song 3',
            'Song 5',
            'Song 6',
          ]);
          expect(find.text('4 upcoming \u00b7 12 min'), findsOneWidget);
        },
      );

      testWidgets(
        'after one swipe, the next swipe removes exactly its own song',
        (tester) async {
          final h = _queue();
          await _open(tester, handler: h);
          await swipe(tester, 'Song 3');
          await swipe(tester, 'Song 5');
          expect(queueTitles(h), ['Song 1', 'Song 2', 'Song 4', 'Song 6']);
          expect(sheetTitles(tester), ['Song 2', 'Song 4', 'Song 6']);
        },
      );

      testWidgets('removing the first upcoming song', (tester) async {
        final h = _queue();
        await _open(tester, handler: h);
        await swipe(tester, 'Song 2');
        expect(queueTitles(h), [
          'Song 1',
          'Song 3',
          'Song 4',
          'Song 5',
          'Song 6',
        ]);
        expect(sheetTitles(tester), ['Song 3', 'Song 4', 'Song 5', 'Song 6']);
      });

      testWidgets('removing the last song', (tester) async {
        final h = _queue();
        await _open(tester, handler: h);
        await swipe(tester, 'Song 6');
        expect(queueTitles(h), [
          'Song 1',
          'Song 2',
          'Song 3',
          'Song 4',
          'Song 5',
        ]);
        expect(sheetTitles(tester), ['Song 2', 'Song 3', 'Song 4', 'Song 5']);
      });

      testWidgets('removing the only song that is not playing', (tester) async {
        final h = _queue(of: 2);
        await _open(tester, handler: h);
        await swipe(tester, 'Song 2');
        expect(queueTitles(h), ['Song 1']);
        expect(find.text('Nothing up next'), findsOneWidget);
        expect(find.text('0 upcoming'), findsOneWidget);
      });

      testWidgets(
        'rapid swipes before the player reports back each remove their own song',
        (tester) async {
          final h = _queue()..removeGate = Completer<void>();
          await _open(tester, handler: h);
          await swipe(tester, 'Song 3');
          await swipe(tester, 'Song 4');
          await swipe(tester, 'Song 5');
          expect(sheetTitles(tester), ['Song 2', 'Song 6']);
          h.removeGate!.complete();
          await tester.pumpAndSettle();
          expect(queueTitles(h), ['Song 1', 'Song 2', 'Song 6']);
          expect(sheetTitles(tester), ['Song 2', 'Song 6']);
          expect(find.text('2 upcoming \u00b7 6 min'), findsOneWidget);
        },
      );

      testWidgets(
        'a removal made before the current song keeps the highlight on it',
        (tester) async {
          final h = _queue(playing: 3);
          await _open(tester, handler: h);
          await h.removeFromQueue(0);
          await tester.pumpAndSettle();
          final now = find.byKey(const Key('queue-now-playing'));
          expect(
            find.descendant(of: now, matching: find.text('Song 3')),
            findsOneWidget,
          );
          expect(sheetTitles(tester), ['Song 4', 'Song 5', 'Song 6']);
          await swipe(tester, 'Song 5');
          expect(queueTitles(h), ['Song 2', 'Song 3', 'Song 4', 'Song 6']);
          expect(
            find.descendant(of: now, matching: find.text('Song 3')),
            findsOneWidget,
          );
          expect(sheetTitles(tester), ['Song 4', 'Song 6']);
        },
      );

      testWidgets(
        'a track change while a removal is in flight keeps the list and highlight right',
        (tester) async {
          final h = _queue()..removeGate = Completer<void>();
          await _open(tester, handler: h);
          await swipe(tester, 'Song 4');
          h.advanceTo(2);
          await tester.pump();
          h.removeGate!.complete();
          await tester.pumpAndSettle();
          expect(queueTitles(h), [
            'Song 1',
            'Song 2',
            'Song 3',
            'Song 5',
            'Song 6',
          ]);
          final now = find.byKey(const Key('queue-now-playing'));
          expect(
            find.descendant(of: now, matching: find.text('Song 3')),
            findsOneWidget,
          );
          expect(sheetTitles(tester), ['Song 5', 'Song 6']);
        },
      );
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

  group('the next song follows repeat mode', () {
    FakePlayer loop(FakeHandler h) => h.player as FakePlayer;
    final next = find.byKey(const Key('queue-next-highlight'));
    Finder inNext(String text) =>
        find.descendant(of: next, matching: find.text(text));

    testWidgets('repeat off highlights the first upcoming song', (
      tester,
    ) async {
      await _open(tester, handler: _queue(playing: 2, of: 4));
      expect(next, findsOneWidget);
      expect(inNext('Song 3'), findsOneWidget);
    });

    testWidgets('repeat one highlights the song that is playing', (
      tester,
    ) async {
      final h = _queue(playing: 2, of: 4);
      loop(h).fakeLoop = LoopMode.one;
      await _open(tester, handler: h);
      expect(next, findsOneWidget);
      expect(inNext('Song 2'), findsOneWidget);
      expect(inNext('Song 3'), findsNothing);
      expect(find.text('Song 3'), findsOneWidget);
    });

    testWidgets('repeat all on the last song highlights the first song', (
      tester,
    ) async {
      final h = _queue(playing: 4, of: 4);
      loop(h).fakeLoop = LoopMode.all;
      await _open(tester, handler: h);
      expect(next, findsOneWidget);
      expect(inNext('Song 1'), findsOneWidget);
      expect(find.text('Nothing up next'), findsNothing);
    });

    testWidgets('repeat off on the last song has nothing next', (tester) async {
      await _open(tester, handler: _queue(playing: 4, of: 4));
      expect(next, findsNothing);
      expect(find.text('Nothing up next'), findsOneWidget);
    });

    testWidgets('shuffle with repeat all highlights what shuffle plays', (
      tester,
    ) async {
      final h = _queue(playing: 1, of: 4);
      h.upcomingOverride = [];
      h.wrapOverride = h.fakeTracks[2];
      loop(h).fakeLoop = LoopMode.all;
      loop(h).fakeShuffle = true;
      await _open(tester, handler: h);
      expect(inNext('Song 3'), findsOneWidget);
    });

    testWidgets('a one song queue: off none, one and all show the song', (
      tester,
    ) async {
      final h = _queue(playing: 1, of: 1);
      await _open(tester, handler: h);
      expect(next, findsNothing);
      loop(h).setLoop(LoopMode.one);
      await tester.pump();
      await tester.pump();
      expect(inNext('Song 1'), findsOneWidget);
      loop(h).setLoop(LoopMode.all);
      await tester.pump();
      await tester.pump();
      expect(inNext('Song 1'), findsOneWidget);
      loop(h).setLoop(LoopMode.off);
      await tester.pump();
      await tester.pump();
      expect(next, findsNothing);
    });

    testWidgets('an empty queue has nothing next in any repeat mode', (
      tester,
    ) async {
      final h = FakeHandler();
      await _open(tester, handler: h);
      for (final mode in LoopMode.values) {
        loop(h).setLoop(mode);
        await tester.pump();
        await tester.pump();
        expect(next, findsNothing);
        expect(find.text('Nothing up next'), findsOneWidget);
      }
    });

    testWidgets('toggling repeat while the queue is open updates it', (
      tester,
    ) async {
      final h = _queue(playing: 2, of: 4);
      await _open(tester, handler: h);
      expect(inNext('Song 3'), findsOneWidget);
      loop(h).setLoop(LoopMode.one);
      await tester.pump();
      await tester.pump();
      expect(inNext('Song 2'), findsOneWidget);
      loop(h).setLoop(LoopMode.off);
      await tester.pump();
      await tester.pump();
      expect(inNext('Song 3'), findsOneWidget);
    });
  });
}
