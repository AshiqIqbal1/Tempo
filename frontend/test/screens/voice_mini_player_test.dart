import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/views/assistant/voice_mini_player.dart';
import 'package:tempo/src/views/assistant/voice_orb.dart';
import 'package:tempo/src/views/assistant/voice_page.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/queue_view.dart';
import 'package:tempo/src/widgets/track_row.dart';

import '../assistant/ui_support.dart';
import '../support/screen_harness.dart';

/// Opens voice mode the way the chat page does.
class _Opener extends StatelessWidget {
  const _Opener();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: ElevatedButton(
        key: const Key('open-voice'),
        onPressed: () => Navigator.of(
          context,
          rootNavigator: true,
        ).push(voicePageRoute(context)),
        child: const Text('voice'),
      ),
    ),
  );
}

const _pill = Key('voice-pill');
const _card = Key('voice-now-playing');

FakeHandler _playing({int queued = 0}) {
  final now = track(
    1,
    title: 'Midnight Embers',
    artist: 'Kaito Mori',
    accent: '#E0607E',
  );
  final rest = [
    for (var i = 0; i < queued; i++)
      track(2 + i, title: i == 0 ? 'Munbe Vaa' : 'Song ${i + 2}'),
  ];
  return FakeHandler()..nowPlaying(now, queue: [now, ...rest]);
}

void main() {
  late AssistantUi ui;

  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    ui = AssistantUi();
    imageCache.clear();
    imageCache.clearLiveImages();
  });
  tearDown(() => ui.dispose());

  Future<void> openVoice(
    WidgetTester tester, {
    FakeHandler? handler,
    double width = 412,
    double height = 915,
  }) async {
    setPhone(tester, width: width, height: height);
    await tester.pumpWidget(ui.app(const _Opener(), handler: handler));
    await settleUi(tester);
    await tester.tap(find.byKey(const Key('open-voice')));
    await settleUi(tester, rounds: 12);
    handler?.markPlaying(true);
    await settleUi(tester, rounds: 2);
  }

  Rect rectOf(WidgetTester tester, Finder finder) => tester.getRect(finder);

  Rect screen(WidgetTester tester) =>
      Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio;

  Future<void> openCard(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('voice-pill-open')));
    await settleUi(tester, rounds: 8);
  }

  group('the pill', () {
    testWidgets('is not there while nothing is playing or queued', (
      tester,
    ) async {
      await openVoice(tester);
      expect(find.byKey(_pill), findsNothing);
      expect(tester.getSize(find.byType(VoiceMiniPlayer)).height, 0);
      expect(find.byType(VoiceOrb), findsOneWidget);
    });

    testWidgets('shows the current song: round 36 cover, bars, one line', (
      tester,
    ) async {
      await openVoice(tester, handler: _playing());
      expect(find.byKey(_pill), findsOneWidget);
      final line = find.descendant(
        of: find.byKey(_pill),
        matching: find.textContaining('Midnight Embers', findRichText: true),
      );
      expect(line, findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(_pill),
          matching: find.textContaining('Kaito Mori', findRichText: true),
        ),
        findsOneWidget,
      );
      final cover = tester.widget<TempoCover>(
        find.descendant(
          of: find.byKey(_pill),
          matching: find.byType(TempoCover),
        ),
      );
      expect(cover.size, 36);
      expect(cover.circle, isTrue);
      expect(
        find.descendant(
          of: find.byKey(_pill),
          matching: find.byType(NowPlayingBars),
        ),
        findsOneWidget,
      );
      final size = tester.getSize(find.byKey(_pill));
      expect(size.height, 48);
      expect(size.width, lessThanOrEqualTo(320));
    });

    testWidgets('sits at the bottom: under the orb, above the hint, centred', (
      tester,
    ) async {
      await openVoice(tester, handler: _playing());
      final pill = rectOf(tester, find.byKey(_pill));
      final orb = rectOf(tester, find.byType(VoiceOrb));
      final say = rectOf(tester, find.byKey(const Key('voice-say')));
      final hint = rectOf(tester, find.byKey(const Key('voice-hint')));
      final handle = rectOf(tester, find.byKey(const Key('voice-handle')));
      expect(pill.top, greaterThanOrEqualTo(say.bottom));
      expect(pill.top, greaterThan(orb.bottom));
      expect(pill.bottom, lessThanOrEqualTo(hint.top));
      expect(pill.top, greaterThan(handle.bottom + 200));
      expect(pill.center.dx, closeTo(screen(tester).center.dx, 0.5));
    });

    testWidgets('the orb stays whole and uncovered on a short phone', (
      tester,
    ) async {
      await openVoice(tester, handler: _playing(), width: 360, height: 640);
      final orb = rectOf(tester, find.byType(VoiceOrb));
      final pill = rectOf(tester, find.byKey(_pill));
      expect(screen(tester).contains(orb.topLeft), isTrue);
      expect(screen(tester).contains(orb.bottomRight), isTrue);
      expect(orb.overlaps(pill), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('pause and play reach the player', (tester) async {
      final h = _playing();
      await openVoice(tester, handler: h);
      await tester.tap(find.byKey(const Key('voice-pill-play')));
      await settleUi(tester, rounds: 2);
      expect(h.pauses, 1);
      h.markPlaying(false);
      await settleUi(tester, rounds: 2);
      await tester.tap(find.byKey(const Key('voice-pill-play')));
      await settleUi(tester, rounds: 2);
      expect(h.plays, 1);
    });

    testWidgets('goes when the queue is cleared', (tester) async {
      final h = _playing();
      await openVoice(tester, handler: h);
      expect(find.byKey(_pill), findsOneWidget);
      await h.clearQueue();
      await settleUi(tester, rounds: 4);
      expect(find.byKey(_pill), findsNothing);
    });

    testWidgets('names itself and its button, with 48 dp targets', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await openVoice(tester, handler: _playing());
      expect(
        tester.getSemantics(find.byKey(const Key('voice-pill-open'))),
        matchesSemantics(
          label: 'Now playing: Midnight Embers, Kaito Mori',
          hint: 'Open the song controls',
          isButton: true,
          hasTapAction: true,
        ),
      );
      expect(
        tester.getSemantics(find.byKey(const Key('voice-pill-play'))),
        matchesSemantics(label: 'Pause', isButton: true, hasTapAction: true),
      );
      final play = tester.getSize(find.byKey(const Key('voice-pill-play')));
      expect(play.width, greaterThanOrEqualTo(48));
      expect(play.height, greaterThanOrEqualTo(48));
      expect(
        tester.getSize(find.byKey(const Key('voice-pill-open'))).height,
        greaterThanOrEqualTo(48),
      );
      semantics.dispose();
    });
  });

  group('the now playing card', () {
    testWidgets('a tap on the pill opens it upward from the pill', (
      tester,
    ) async {
      await openVoice(tester, handler: _playing(queued: 4));
      final pill = rectOf(tester, find.byKey(_pill));
      await openCard(tester);
      expect(find.byKey(_card), findsOneWidget);
      final card = rectOf(tester, find.byKey(_card));
      expect(card.top, lessThan(pill.top));
      expect(card.bottom, closeTo(pill.bottom, 1));
      expect(screen(tester).contains(card.topLeft), isTrue);
      expect(find.text('NOW PLAYING'), findsOneWidget);
      final cover = tester.widget<TempoCover>(
        find
            .descendant(
              of: find.byKey(_card),
              matching: find.byType(TempoCover),
            )
            .first,
      );
      expect(cover.size, 72);
      expect(
        find.descendant(
          of: find.byKey(_card),
          matching: find.text('Midnight Embers'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('voice-now-next-row')),
          matching: find.textContaining('Munbe Vaa', findRichText: true),
        ),
        findsOneWidget,
      );
      expect(find.text('4 queued'), findsOneWidget);
    });

    testWidgets('no Next row when nothing comes after', (tester) async {
      await openVoice(tester, handler: _playing());
      await openCard(tester);
      expect(find.byKey(const Key('voice-now-next-row')), findsNothing);
    });

    testWidgets('progress and times follow the player', (tester) async {
      final h = _playing();
      await openVoice(tester, handler: h);
      await openCard(tester);
      (h.player as FakePlayer).positions.add(const Duration(minutes: 1));
      await settleUi(tester, rounds: 2);
      expect(find.text('1:00'), findsOneWidget);
      expect(find.text('3:00'), findsOneWidget);
      final line = tester.getSize(find.byKey(const Key('voice-now-progress')));
      final fill = tester.getSize(
        find.byKey(const Key('voice-now-progress-fill')),
      );
      expect(fill.width, closeTo(line.width / 3, 1));
    });

    testWidgets('replay, previous, play, next reach the player', (
      tester,
    ) async {
      final h = _playing(queued: 2);
      await openVoice(tester, handler: h);
      await openCard(tester);
      await tester.tap(find.byKey(const Key('voice-now-replay')));
      await tester.tap(find.byKey(const Key('voice-now-previous')));
      await tester.tap(find.byKey(const Key('voice-now-play')));
      await tester.tap(find.byKey(const Key('voice-now-next')));
      await settleUi(tester, rounds: 2);
      expect(h.seeked, [Duration.zero]);
      expect(h.skipsPrevious, 1);
      expect(h.pauses, 1);
      expect(h.skipsNext, 1);
      // The controls leave the card open.
      expect(find.byKey(_card), findsOneWidget);
    });

    testWidgets('the queue button opens the queue', (tester) async {
      await openVoice(tester, handler: _playing(queued: 2));
      await openCard(tester);
      await tester.tap(find.byKey(const Key('voice-now-queue')));
      await settleUi(tester, rounds: 8);
      expect(find.byType(QueueSheet), findsOneWidget);
    });

    testWidgets('a tap outside closes it', (tester) async {
      await openVoice(tester, handler: _playing());
      await openCard(tester);
      await tester.tapAt(const Offset(206, 60));
      await settleUi(tester, rounds: 8);
      expect(find.byKey(_card), findsNothing);
      expect(find.byKey(_pill), findsOneWidget);
      expect(find.byType(VoicePage), findsOneWidget);
    });

    testWidgets('a swipe down on it closes it, and not voice mode', (
      tester,
    ) async {
      await openVoice(tester, handler: _playing());
      await openCard(tester);
      await tester.fling(find.byKey(_card), const Offset(0, 200), 1000);
      await settleUi(tester, rounds: 12);
      expect(find.byKey(_card), findsNothing);
      expect(find.byType(VoicePage), findsOneWidget);
    });

    testWidgets('back closes it first, then voice mode', (tester) async {
      await openVoice(tester, handler: _playing());
      await openCard(tester);
      await tester.binding.handlePopRoute();
      await settleUi(tester, rounds: 8);
      expect(find.byKey(_card), findsNothing);
      expect(find.byType(VoicePage), findsOneWidget);
    });

    testWidgets('closes when the queue is cleared', (tester) async {
      final h = _playing();
      await openVoice(tester, handler: h);
      await openCard(tester);
      await h.clearQueue();
      await settleUi(tester, rounds: 8);
      expect(find.byKey(_card), findsNothing);
      expect(find.byKey(_pill), findsNothing);
    });

    testWidgets('every control is named and at least 48 dp', (tester) async {
      final semantics = tester.ensureSemantics();
      await openVoice(tester, handler: _playing(queued: 2));
      await openCard(tester);
      const names = {
        'voice-now-replay': 'Play from the start',
        'voice-now-previous': 'Previous',
        'voice-now-play': 'Pause',
        'voice-now-next': 'Next',
        'voice-now-queue': 'Queue',
      };
      for (final MapEntry(key: key, value: label) in names.entries) {
        final finder = find.byKey(Key(key));
        final node = tester.getSemantics(finder);
        expect(node.label, label, reason: key);
        expect(node.flagsCollection.isButton, isTrue, reason: key);
        expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
        final size = tester.getSize(finder);
        expect(size.width, greaterThanOrEqualTo(48), reason: key);
        expect(size.height, greaterThanOrEqualTo(48), reason: key);
      }
      expect(
        tester.getSemantics(find.byKey(const Key('voice-now-barrier'))).label,
        'Close the song controls',
      );
      semantics.dispose();
    });
  });

  group('voice mode keeps working', () {
    testWidgets('the controls never start or stop listening', (tester) async {
      final h = _playing(queued: 2);
      await openVoice(tester, handler: h);
      final listens = ui.input.listens;
      final stops = ui.input.stops;
      final cancels = ui.input.cancels;
      await tester.tap(find.byKey(const Key('voice-pill-play')));
      await openCard(tester);
      await tester.tap(find.byKey(const Key('voice-now-next')));
      await tester.tap(find.byKey(const Key('voice-now-previous')));
      await tester.tapAt(const Offset(206, 60));
      await settleUi(tester, rounds: 4);
      expect(ui.input.listens, listens);
      expect(ui.input.stops, stops);
      expect(ui.input.cancels, cancels);
      final orb = tester.getSemantics(find.byKey(const Key('voice-orb')));
      expect(orb.label, 'Listening');
    });

    testWidgets('on its side the pill sits under the words, beside the orb', (
      tester,
    ) async {
      await openVoice(tester, handler: _playing(), width: 915, height: 412);
      final orb = rectOf(tester, find.byType(VoiceOrb));
      final say = rectOf(tester, find.byKey(const Key('voice-say')));
      final pill = rectOf(tester, find.byKey(_pill));
      expect(pill.left, greaterThan(orb.right));
      expect(pill.top, greaterThanOrEqualTo(say.bottom));
      expect(pill.center.dx, closeTo(say.center.dx, 1));
      expect(screen(tester).contains(orb.topLeft), isTrue);
      expect(screen(tester).contains(orb.bottomRight), isTrue);
      expect(screen(tester).contains(pill.bottomRight), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('on its side the card opens over the words, on screen', (
      tester,
    ) async {
      await openVoice(
        tester,
        handler: _playing(queued: 3),
        width: 915,
        height: 412,
      );
      await openCard(tester);
      final card = rectOf(tester, find.byKey(_card));
      final orb = rectOf(tester, find.byType(VoiceOrb));
      expect(screen(tester).contains(card.topLeft), isTrue);
      expect(screen(tester).contains(card.bottomRight), isTrue);
      expect(card.left, greaterThan(orb.right));
      expect(tester.takeException(), isNull);
    });
  });
}
