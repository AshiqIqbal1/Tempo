import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/queue_now_playing.dart';
import 'package:tempo/src/widgets/track_row.dart';

import '../support/screen_harness.dart';

const _accent = Color(0xFF3FD6D3);

TrackModel _song({
  String title = 'Midnight Embers',
  String artist = 'Kaito Mori',
}) => track(9, title: title, artist: artist, accent: '#3FD6D3');

FakePlayer _player(FakeHandler h) => h.player as FakePlayer;

/// The card alone, in the sheet's Material, as the Queue sheet draws it.
Future<FakeHandler> _open(
  WidgetTester tester, {
  FakeHandler? handler,
  TrackModel? song,
  double textScale = 1.0,
  double width = 360,
  bool playing = true,
  bool failingCovers = false,
}) async {
  setPhone(tester, width: width, textScale: textScale);
  final t = song ?? _song();
  final h = handler ?? (FakeHandler()..nowPlaying(t));
  Widget home = Material(
    type: MaterialType.transparency,
    child: Align(
      alignment: Alignment.topCenter,
      child: QueueNowPlaying(
        handler: h,
        track: t,
        coverUrl: 'http://tempo.test/art/${t.id}',
      ),
    ),
  );
  if (failingCovers) {
    home = CoverImages(
      resolver: (_) => TestCovers.resolve('http://x/missing'),
      child: home,
    );
  }
  await tester.pumpWidget(host(home, handler: h));
  await settleScreen(tester, rounds: 2);
  // The real handler reports `playing: false` shortly after construction, so
  // the flag is set once the card has settled.
  h.markPlaying(playing);
  await tester.pump(Duration.zero);
  await tester.pump(Duration.zero);
  return h;
}

Future<void> _position(
  WidgetTester tester,
  FakeHandler h,
  Duration position,
) async {
  _player(h).positions.add(position);
  await tester.pump(Duration.zero);
  await tester.pump(Duration.zero);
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

  final now = find.byKey(const Key('queue-now-playing'));
  final pause = find.byKey(const Key('queue-now-pause'));
  final next = find.byKey(const Key('queue-now-next'));
  final progress = find.byKey(const Key('queue-now-progress'));
  final fill = find.byKey(const Key('queue-now-progress-fill'));

  group('the card', () {
    testWidgets('shows the title, the artist, the bars and a 52 dp cover', (
      tester,
    ) async {
      await _open(tester);
      expect(find.text('Midnight Embers'), findsOneWidget);
      expect(find.text('Kaito Mori'), findsOneWidget);
      expect(
        find.descendant(of: now, matching: find.byType(NowPlayingBars)),
        findsOneWidget,
      );
      expect(tester.getSize(find.byType(TempoCover)).width, 52);
    });

    testWidgets('the title is in the accent, the artist in secondary text', (
      tester,
    ) async {
      await _open(tester);
      final title = tester.widget<Text>(find.text('Midnight Embers'));
      expect(title.style!.color, _accent);
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
      final artist = tester.widget<Text>(find.text('Kaito Mori'));
      expect(artist.style!.color, TempoTokens.colors.textSecondary);
      expect(artist.maxLines, 1);
      expect(artist.overflow, TextOverflow.ellipsis);
    });

    testWidgets('sits in 12 by 4 dp of padding', (tester) async {
      await _open(tester);
      final pad = tester.widget<Padding>(now);
      expect(
        pad.padding,
        EdgeInsets.symmetric(
          horizontal: TempoTokens.space.sm,
          vertical: TempoTokens.space.xxs,
        ),
      );
    });

    testWidgets('the first box under the padding is the tinted, 20 dp card', (
      tester,
    ) async {
      await _open(tester);
      final deco = tester.widget<DecoratedBox>(
        find.descendant(of: now, matching: find.byType(DecoratedBox)).first,
      );
      final box = deco.decoration as BoxDecoration;
      expect(
        box.color,
        Color.alphaBlend(
          _accent.withValues(alpha: TempoTokens.wash.tintSoft),
          TempoTokens.colors.surface1,
        ),
      );
      expect(box.borderRadius, TempoTokens.radius.cardAll);
    });

    testWidgets('is at least 68 dp tall', (tester) async {
      await _open(tester);
      final card = find.descendant(
        of: now,
        matching: find.byType(DecoratedBox),
      );
      expect(tester.getSize(card.first).height, greaterThanOrEqualTo(68));
    });

    testWidgets('tapping the card does nothing', (tester) async {
      final h = await _open(tester);
      await tester.tap(find.text('Midnight Embers'));
      await tester.tap(find.byType(TempoCover));
      await tester.pump();
      expect(h.plays + h.pauses + h.skipsNext + h.skipsPrevious, 0);
      expect(h.seeked, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('announces the song and that it is playing', (tester) async {
      final handle = tester.ensureSemantics();
      await _open(tester);
      final info = tester.getSemantics(find.text('Midnight Embers'));
      expect(info.label, 'Midnight Embers, Kaito Mori');
      handle.dispose();
    });
  });

  group('the controls', () {
    testWidgets('pause pauses while playing', (tester) async {
      final h = await _open(tester);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
      await tester.tap(pause);
      expect(h.pauses, 1);
      expect(h.plays, 0);
    });

    testWidgets('the same button plays when paused', (tester) async {
      final h = await _open(tester, playing: false);
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
      expect(find.byIcon(Icons.pause_rounded), findsNothing);
      await tester.tap(pause);
      expect(h.plays, 1);
      expect(h.pauses, 0);
    });

    testWidgets('the glyph follows the playback state', (tester) async {
      final h = await _open(tester);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      h.markPlaying(false);
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
      h.markPlaying(true);
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    });

    testWidgets('a card opened while playing has the right glyph at once', (
      tester,
    ) async {
      final h = await _open(tester);
      // Open it again, as the sheet does: the first frame must not wait for
      // the stream to say what it already knows.
      await tester.pumpWidget(const SizedBox());
      final t = _song();
      await tester.pumpWidget(
        host(
          Material(
            type: MaterialType.transparency,
            child: QueueNowPlaying(handler: h, track: t, coverUrl: ''),
          ),
          handler: h,
        ),
      );
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    });

    testWidgets('next skips to the next song', (tester) async {
      final h = await _open(tester);
      await tester.tap(next);
      expect(h.skipsNext, 1);
      expect(find.byIcon(Icons.skip_next_rounded), findsOneWidget);
    });

    testWidgets('both buttons are at least 44 by 44 dp, 48 here', (
      tester,
    ) async {
      await _open(tester);
      for (final button in [pause, next]) {
        final size = tester.getSize(button);
        expect(size.width, greaterThanOrEqualTo(44));
        expect(size.height, greaterThanOrEqualTo(44));
        expect(size.width, 48);
        expect(size.height, 48);
      }
    });

    testWidgets('pause is a 40 dp white circle with a dark glyph', (
      tester,
    ) async {
      await _open(tester);
      final circle = find.descendant(
        of: pause,
        matching: find.byType(Material),
      );
      final material = tester.widget<Material>(circle);
      expect(material.color, TempoTokens.colors.white);
      expect(material.shape, const CircleBorder());
      expect(tester.getSize(circle), const Size(40, 40));
      final glyph = tester.widget<Icon>(find.byIcon(Icons.pause_rounded));
      expect(glyph.color, TempoTokens.colors.onAccentDark);
    });

    testWidgets('next uses the text colour', (tester) async {
      await _open(tester);
      final glyph = tester.widget<Icon>(find.byIcon(Icons.skip_next_rounded));
      final button = tester.widget<IconButton>(next);
      expect(button.color, TempoTokens.colors.text);
      expect(glyph.icon, Icons.skip_next_rounded);
    });

    testWidgets('the buttons have labels for a screen reader', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await _open(tester);
      expect(find.bySemanticsLabel('Pause'), findsOneWidget);
      expect(find.bySemanticsLabel('Play'), findsNothing);
      expect(find.bySemanticsLabel('Next'), findsOneWidget);
      h.markPlaying(false);
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);
      expect(find.bySemanticsLabel('Play'), findsOneWidget);
      expect(find.bySemanticsLabel('Pause'), findsNothing);
      handle.dispose();
    });
  });

  group('the progress line', () {
    testWidgets('is 3 dp, inset 20 dp from each side of the card', (
      tester,
    ) async {
      await _open(tester);
      final card = tester.getRect(
        find.descendant(of: now, matching: find.byType(DecoratedBox)).first,
      );
      final line = tester.getRect(progress);
      expect(line.height, 3);
      expect(line.left - card.left, 20);
      expect(card.right - line.right, 20);
      expect(line.bottom, card.bottom);
    });

    testWidgets('starts empty', (tester) async {
      await _open(tester);
      expect(tester.getSize(fill).width, 0);
    });

    testWidgets('the fill follows the position', (tester) async {
      final h = await _open(tester);
      final track = tester.getSize(progress).width;
      await _position(tester, h, const Duration(seconds: 90));
      expect(tester.getSize(fill).width, closeTo(track / 2, 1));
      expect(tester.getSize(fill).height, 3);
      await _position(tester, h, const Duration(seconds: 45));
      expect(tester.getSize(fill).width, closeTo(track / 4, 1));
      await _position(tester, h, const Duration(minutes: 3));
      expect(tester.getSize(fill).width, closeTo(track, 1));
    });

    testWidgets('a position past the end stays inside the line', (
      tester,
    ) async {
      final h = await _open(tester);
      final track = tester.getSize(progress).width;
      await _position(tester, h, const Duration(minutes: 5));
      expect(tester.getSize(fill).width, closeTo(track, 1));
    });

    testWidgets('no duration means an empty line, not a crash', (tester) async {
      final h = FakeHandler()..nowPlaying(_song());
      _player(h).fakeDuration = null;
      await _open(tester, handler: h);
      await _position(tester, h, const Duration(seconds: 30));
      expect(tester.getSize(fill).width, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the fill is the accent and the line is the outline colour', (
      tester,
    ) async {
      final h = await _open(tester);
      await _position(tester, h, const Duration(seconds: 90));
      final fillBox =
          tester.widget<DecoratedBox>(fill).decoration as BoxDecoration;
      expect(fillBox.color, _accent);
      expect(fillBox.color, isNot(TempoTokens.colors.white));
      final trackBox =
          tester
                  .widget<DecoratedBox>(
                    find
                        .descendant(
                          of: progress,
                          matching: find.byType(DecoratedBox),
                        )
                        .first,
                  )
                  .decoration
              as BoxDecoration;
      expect(trackBox.color, TempoTokens.colors.outline);
    });

    testWidgets('has its own repaint boundary and is display only', (
      tester,
    ) async {
      final h = await _open(tester);
      // A boundary that belongs to the card, not just the app's own.
      expect(
        find.descendant(
          of: find.descendant(of: now, matching: find.byType(RepaintBoundary)),
          matching: progress,
        ),
        findsOneWidget,
      );
      await tester.tapAt(tester.getCenter(progress));
      await tester.pump();
      expect(h.seeked, isEmpty);
      expect(_player(h).seeks, isEmpty);
    });
  });

  group('long and international text, large type', () {
    for (final scale in [1.0, 1.3]) {
      testWidgets('a long title and artist at ${scale}x do not overflow', (
        tester,
      ) async {
        await _open(
          tester,
          song: _song(title: Edge.longTitle, artist: Edge.longArtist),
          textScale: scale,
        );
        expect(tester.takeException(), isNull);
        final card = find.descendant(
          of: now,
          matching: find.byType(DecoratedBox),
        );
        expect(tester.getSize(card.first).height, greaterThanOrEqualTo(68));
        expect(tester.getSize(card.first).width, 360 - 2 * 12);
        // Both buttons stay on screen and tappable.
        expect(tester.getRect(next).right, lessThanOrEqualTo(360));
        expect(tester.getSize(pause).width, 48);
      });
    }

    testWidgets('the card grows, it does not clip, at 1.3x', (tester) async {
      await _open(tester, textScale: 1.3);
      final card = find.descendant(
        of: now,
        matching: find.byType(DecoratedBox),
      );
      final cardRect = tester.getRect(card.first);
      final title = tester.getRect(find.text('Midnight Embers'));
      final artist = tester.getRect(find.text('Kaito Mori'));
      expect(title.top, greaterThanOrEqualTo(cardRect.top));
      expect(artist.bottom, lessThanOrEqualTo(tester.getRect(progress).top));
    });

    testWidgets('right to left and emoji titles lay out', (tester) async {
      for (final (title, artist) in [
        (Edge.arabic, Edge.hebrew),
        (Edge.japanese, Edge.emoji),
        (Edge.emoji, Edge.arabic),
      ]) {
        await _open(
          tester,
          song: _song(title: title, artist: artist),
          textScale: 1.3,
        );
        expect(tester.takeException(), isNull);
        expect(find.text(title), findsOneWidget);
      }
    });

    testWidgets('a missing cover keeps the accent tile', (tester) async {
      await _open(tester, failingCovers: true);
      await settleScreen(tester);
      expect(find.byKey(const Key('cover-placeholder')), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });
}
