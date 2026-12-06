import 'dart:ui' show SemanticsAction;

import 'package:flutter/cupertino.dart' show CupertinoSlider;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/cover_cache.dart';
import 'package:tempo/src/widgets/full_player.dart';
import 'package:tempo/src/widgets/queue_view.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';

import '../support/screen_harness.dart';

/// S08/S09 Now Playing (cover wash, plain seek bar in the waveform slot) and
/// E3 (the Up next card).
final _requests = <Uri>[];

Future<http.Response> _server(http.Request r) async {
  _requests.add(r.url);
  if (r.url.path == '/playlists') return jsonResponse([]);
  return http.Response('not found', 404);
}

void _test(String name, Future<void> Function(WidgetTester tester) body) =>
    clientTestWidgets(name, body, respond: _server);

TrackModel _t(int id, {String? accent, String? title, String? artist}) => track(
  id,
  title: title ?? 'Song $id',
  artist: artist ?? 'Artist $id',
  album: 'Album $id',
  accent: accent ?? '#3FD6D3',
);

/// Playing the last of 3 songs (no Up next card) unless told otherwise.
FakeHandler _handler({
  int playing = 3,
  int of = 3,
  String? accent,
  String? title,
  String? artist,
}) {
  final queue = [for (var i = 1; i <= of; i++) _t(i, accent: accent)];
  queue[playing - 1] = _t(
    playing,
    accent: accent,
    title: title,
    artist: artist,
  );
  return FakeHandler()..nowPlaying(queue[playing - 1], queue: queue);
}

/// The Assistant as the server last reported it: the Ask button shows only
/// when its tab does.
class _Availability extends AssistantAvailabilityNotifier {
  _Availability(this.visible);

  final bool visible;

  @override
  AssistantAvailability build() =>
      AssistantAvailability(visible: visible, loaded: true);
}

Future<void> _open(
  WidgetTester tester, {
  FakeHandler? handler,
  double width = 360,
  double height = 800,
  double textScale = 1.0,
  bool failingCovers = false,
  bool playing = true,
  bool assistant = false,
}) async {
  setPhone(tester, width: width, height: height, textScale: textScale);
  final h = handler ?? _handler();
  Widget home = Align(
    alignment: Alignment.bottomCenter,
    child: const FullPlayer(),
  );
  if (failingCovers) {
    home = CoverImages(
      resolver: (_) => TestCovers.resolve('http://x/missing'),
      child: home,
    );
  }
  await tester.pumpWidget(
    host(
      home,
      handler: h,
      overrides: [
        assistantAvailabilityProvider.overrideWith(
          () => _Availability(assistant),
        ),
      ],
    ),
  );
  await settleScreen(tester);
  h.markPlaying(playing);
  await tester.pump(Duration.zero);
  await tester.pump(Duration.zero);
}

Future<void> _pumpEvents(WidgetTester tester) async {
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
    _requests.clear();
  });

  group('background: an accent wash, not a blurred cover', () {
    _test('no blur or image filter anywhere', (tester) async {
      await _open(tester);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
    });

    _test('the cover is drawn once, at foreground size', (tester) async {
      await _open(tester);
      // The old player drew the full-size art a second time, blurred, behind
      // everything. Now the only image is the cover itself.
      expect(find.byType(Image), findsOneWidget);
    });

    _test('the wash is the Library\'s Deeper wash', (tester) async {
      await _open(tester);
      const accent = Color(0xFF3FD6D3);
      const w = TempoTokens.wash;
      final wash = find.byKey(const Key('deeper-wash'));
      expect(wash, findsOneWidget);
      final g =
          (tester.widget<DecoratedBox>(wash).decoration as BoxDecoration)
                  .gradient
              as LinearGradient;
      expect(g.colors, [
        accent.withValues(alpha: w.deepTop),
        accent.withValues(alpha: w.deepMid),
        accent.withValues(alpha: w.transparent),
      ]);
      expect(g.stops, [0, w.deepMidStop, 1]);
      expect(g.begin, Alignment.topCenter);
      expect(g.end, Alignment.bottomCenter);
      expect(tester.getSize(wash).height, 760);
      expect(
        tester.getTopLeft(wash).dy,
        tester.getTopLeft(find.byType(FullPlayer)).dy,
      );
    });

    _test('the page under the wash is Dark grey, and fills the sheet', (
      tester,
    ) async {
      await _open(tester);
      final page = find.byKey(const Key('player-page'));
      expect(tester.widget<ColoredBox>(page).color.toARGB32(), 0xFF121216);
      expect(tester.getSize(page), tester.getSize(find.byType(FullPlayer)));
    });

    for (final c in {
      'grey': '#808080',
      'black': '#000000',
      'white': '#FFFFFF',
      'broken': 'nope',
    }.entries) {
      _test('a ${c.key} cover gives the fallback wash', (tester) async {
        await _open(tester, handler: _handler(accent: c.value));
        final g =
            (tester
                            .widget<DecoratedBox>(
                              find.byKey(const Key('deeper-wash')),
                            )
                            .decoration
                        as BoxDecoration)
                    .gradient
                as LinearGradient;
        expect(
          g.colors.first,
          const Color(0xFFFF5A36).withValues(alpha: TempoTokens.wash.deepTop),
        );
      });
    }

    _test('a very bright yellow cover keeps the play button legible', (
      tester,
    ) async {
      await _open(tester, handler: _handler(accent: '#FFE600'));
      final play = tester.widget<Material>(
        find
            .descendant(
              of: find.byKey(const Key('play-button')),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(play.color!.toARGB32(), 0xFFFFE600);
      final icon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(const Key('play-button')),
          matching: find.byType(Icon),
        ),
      );
      expect(icon.color, TempoTokens.colors.onAccentDark);
    });
  });

  group('the cover', () {
    _test('fills the width inside the gutters, 28 dp corners', (tester) async {
      await _open(tester);
      final cover = find.byKey(const Key('player-cover'));
      expect(tester.getSize(cover).width, 360 - 2 * TempoTokens.size.gutter);
      expect(tester.getSize(cover).height, tester.getSize(cover).width);
      final widget = tester.widget<TempoCover>(
        find.descendant(of: cover, matching: find.byType(TempoCover)),
      );
      expect(widget.radius, TempoTokens.radius.heroAll);
    });

    _test('decodes at the size it is shown, not at full size', (tester) async {
      await _open(tester);
      final image =
          tester.widget<Image>(find.byType(Image)).image as ResizeImage;
      expect(image.width, coverDecodeWidth(328, 2));
      expect(image.allowUpscaling, isFalse);
    });

    _test('a missing cover keeps an accent tile with a note', (tester) async {
      await _open(tester, failingCovers: true);
      expect(find.byKey(const Key('cover-placeholder')), findsWidgets);
      expect(find.byIcon(Icons.music_note_rounded), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('title and artist', () {
    _test('title is the 28 sp display style, artist and album below', (
      tester,
    ) async {
      await _open(
        tester,
        handler: _handler(title: 'Midnight Embers', artist: 'Kaito Mori'),
      );
      final title = tester.widget<Text>(find.text('Midnight Embers'));
      expect(title.style!.fontSize, 28);
      expect(title.maxLines, 1);
      expect(find.text('Kaito Mori · Album 3'), findsOneWidget);
    });
  });

  group('the top row says where the song is playing from', () {
    _test('PLAYING FROM over the album, in place of NOW PLAYING', (
      tester,
    ) async {
      await _open(tester);
      expect(find.text('NOW PLAYING'), findsNothing);
      final label = find.text('PLAYING FROM');
      expect(label, findsOneWidget);
      final album = find.text('Album 3');
      expect(album, findsOneWidget);
      expect(
        tester.getCenter(label).dy,
        lessThan(tester.getCenter(album).dy),
        reason: 'the small label is above the album name',
      );
      expect(tester.getCenter(label).dx, closeTo(180, 1));
      expect(tester.getCenter(album).dx, closeTo(180, 1));
    });

    _test('the label is the small caps label, the album a 16 sp title', (
      tester,
    ) async {
      await _open(tester);
      final label = tester.widget<Text>(find.text('PLAYING FROM'));
      expect(label.style!.fontSize, TempoTokens.type.label.fontSize);
      expect(label.style!.color, TempoTokens.colors.onWashMuted);
      final album = tester.widget<Text>(find.text('Album 3'));
      expect(album.style!.fontSize, 16);
      expect(album.style!.color, TempoTokens.colors.text);
      expect(album.maxLines, 1);
      expect(album.overflow, TextOverflow.ellipsis);
    });

    _test('a very long album name is cut on one line', (tester) async {
      final queue = [
        track(1, title: 'One', album: Edge.longTitle, accent: '#3FD6D3'),
      ];
      await _open(
        tester,
        handler: FakeHandler()..nowPlaying(queue.single, queue: queue),
        textScale: 1.3,
      );
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.text(Edge.longTitle)).height, lessThan(40));
    });

    _test('the album follows the song', (tester) async {
      final h = _handler(playing: 1, of: 4);
      await _open(tester, handler: h);
      expect(find.text('Album 1'), findsOneWidget);
      final queue = [for (var i = 1; i <= 4; i++) _t(i)];
      h.nowPlaying(queue[1], queue: queue);
      await _pumpEvents(tester);
      expect(find.text('Album 2'), findsOneWidget);
      expect(find.text('Album 1'), findsNothing);
    });

    _test('close and add to playlist stay 48 dp, on the two sides', (
      tester,
    ) async {
      await _open(tester);
      final close = tester.getRect(find.byTooltip('Close player'));
      final add = tester.getRect(find.byTooltip('Add to playlist'));
      expect(close.width, greaterThanOrEqualTo(48));
      expect(close.height, greaterThanOrEqualTo(48));
      expect(add.width, greaterThanOrEqualTo(48));
      expect(add.height, greaterThanOrEqualTo(48));
      expect(close.center.dx, lessThan(add.center.dx));
      expect(close.center.dy, add.center.dy);
    });

    _test('with no song it still says NOW PLAYING', (tester) async {
      await _open(tester, handler: FakeHandler());
      expect(find.text('NOW PLAYING'), findsOneWidget);
      expect(find.text('PLAYING FROM'), findsNothing);
    });

    _test('the row is no taller than it was with one line', (tester) async {
      await _open(tester);
      final close = tester.getRect(find.byTooltip('Close player'));
      final cover = tester.getRect(find.byKey(const Key('player-cover')));
      // The cover starts one small gap under the 48 dp row.
      expect(cover.top - close.bottom, TempoTokens.space.sm);
    });
  });

  group('the seek bar sits where the waveform was', () {
    Future<void> at(WidgetTester tester, Duration position) async {
      final h = _handler();
      await _open(tester, handler: h);
      (h.player as FakePlayer).positions.add(position);
      await _pumpEvents(tester);
    }

    _test('is a plain 8 dp bar, not bars', (tester) async {
      await _open(tester);
      final bar = find.byKey(const Key('seek-bar'));
      expect(bar, findsOneWidget);
      expect(tester.getSize(find.byKey(const Key('seek-track'))).height, 8);
      // No painted waveform inside it.
      expect(
        find.descendant(of: bar, matching: find.byType(CustomPaint)),
        findsNothing,
      );
      expect(
        tester.getSize(bar).height,
        greaterThanOrEqualTo(TempoTokens.size.minTouch),
      );
    });

    _test('the filled part is the accent, a third of the way at 1:00', (
      tester,
    ) async {
      await at(tester, const Duration(minutes: 1));
      final track = tester.getSize(find.byKey(const Key('seek-track'))).width;
      final fill = find.byKey(const Key('seek-fill'));
      expect(tester.getSize(fill).width, closeTo(track / 3, 1));
      final box = tester.widget<DecoratedBox>(fill);
      expect((box.decoration as BoxDecoration).color!.toARGB32(), 0xFF3FD6D3);
    });

    _test('shows elapsed and remaining time as m:ss', (tester) async {
      await at(tester, const Duration(minutes: 1, seconds: 5));
      expect(find.text('1:05'), findsOneWidget);
      expect(find.text('-1:55'), findsOneWidget);
    });

    _test('tapping a point seeks to it', (tester) async {
      final h = _handler();
      await _open(tester, handler: h);
      final bar = find.byKey(const Key('seek-bar'));
      final rect = tester.getRect(bar);
      await tester.tapAt(Offset(rect.left + rect.width * 0.25, rect.center.dy));
      expect(h.seeked.single.inSeconds, closeTo(45, 1));
    });

    _test('dragging along it seeks as it goes', (tester) async {
      final h = _handler();
      await _open(tester, handler: h);
      final rect = tester.getRect(find.byKey(const Key('seek-bar')));
      final gesture = await tester.startGesture(
        Offset(rect.left + 4, rect.center.dy),
      );
      await gesture.moveTo(
        Offset(rect.left + rect.width * 0.5, rect.center.dy),
      );
      await gesture.moveTo(
        Offset(rect.left + rect.width * 0.75, rect.center.dy),
      );
      await gesture.up();
      expect(h.seeked, isNotEmpty);
      expect(h.seeked.last.inSeconds, closeTo(135, 3));
    });

    _test('a screen reader can adjust it', (tester) async {
      final handle = tester.ensureSemantics();
      final h = _handler();
      await _open(tester, handler: h);
      final node = tester.getSemantics(find.byKey(const Key('seek-bar')));
      expect(node.label, contains('Seek'));
      final data = node.getSemanticsData();
      expect(data.hasAction(SemanticsAction.increase), isTrue);
      expect(data.hasAction(SemanticsAction.decrease), isTrue);
      handle.dispose();
    });

    _test('an unknown duration does not divide by zero', (tester) async {
      final h = _handler();
      (h.player as FakePlayer).fakeDuration = null;
      await _open(tester, handler: h);
      expect(tester.takeException(), isNull);
    });
  });

  group('controls', () {
    _test('the play button is an 84 dp accent circle, pause while playing', (
      tester,
    ) async {
      await _open(tester);
      final play = find.byKey(const Key('play-button'));
      expect(tester.getSize(play), const Size.square(84));
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    });

    _test('it pauses, and plays when paused', (tester) async {
      final h = _handler();
      await _open(tester, handler: h);
      await tester.tap(find.byKey(const Key('play-button')));
      expect(h.pauses, 1);
      h.markPlaying(false);
      await _pumpEvents(tester);
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
      await tester.tap(find.byKey(const Key('play-button')));
      expect(h.plays, 1);
    });

    _test('previous and next', (tester) async {
      final h = _handler();
      await _open(tester, handler: h);
      await tester.tap(find.byTooltip('Previous'));
      await tester.tap(find.byTooltip('Next'));
      expect(h.skipsPrevious, 1);
      expect(h.skipsNext, 1);
    });

    _test('shuffle toggles and is accent coloured when on', (tester) async {
      final h = _handler();
      await _open(tester, handler: h);
      Color shuffleColour() => tester
          .widget<Icon>(
            find.descendant(
              of: find.byTooltip('Shuffle'),
              matching: find.byType(Icon),
            ),
          )
          .color!;
      expect(shuffleColour(), TempoTokens.colors.textSecondary);
      (h.player as FakePlayer).setShuffle(true);
      await _pumpEvents(tester);
      expect(shuffleColour().toARGB32(), 0xFF3FD6D3);
      await tester.tap(find.byTooltip('Shuffle'));
      expect(h.shuffles, 1);
    });

    _test('repeat cycles and shows repeat one', (tester) async {
      final h = _handler();
      await _open(tester, handler: h);
      await tester.tap(find.byTooltip('Repeat'));
      expect(h.loopCycles, 1);
      (h.player as FakePlayer).setLoop(LoopMode.one);
      await _pumpEvents(tester);
      expect(find.byIcon(Icons.repeat_one_rounded), findsOneWidget);
    });

    _test('every control is at least 48 dp', (tester) async {
      await _open(tester);
      for (final tip in ['Previous', 'Next', 'Shuffle', 'Repeat']) {
        final s = tester.getSize(find.byTooltip(tip));
        expect(s.width, greaterThanOrEqualTo(48), reason: tip);
        expect(s.height, greaterThanOrEqualTo(48), reason: tip);
      }
    });

    _test('there is no volume slider: the phone\'s own buttons set it', (
      tester,
    ) async {
      final h = _handler();
      await _open(tester, handler: h);
      expect(find.byType(Slider), findsNothing);
      expect(find.byType(CupertinoSlider), findsNothing);
      expect(find.byIcon(Icons.volume_down_rounded), findsNothing);
      expect(find.byIcon(Icons.volume_up_rounded), findsNothing);
      expect(find.bySemanticsLabel(RegExp('[Vv]olume')), findsNothing);
      expect((h.player as FakePlayer).fakeVolume, 1);
    });

    _test('no volume slider in landscape either', (tester) async {
      await _open(tester, width: 740, height: 360);
      expect(find.byType(Slider), findsNothing);
      expect(find.byIcon(Icons.volume_down_rounded), findsNothing);
      expect(find.byIcon(Icons.volume_up_rounded), findsNothing);
    });

    _test('the footer still shows Up next or the queue button', (tester) async {
      await _open(tester, handler: _handler(playing: 1, of: 3));
      expect(find.text('UP NEXT'), findsOneWidget);
    });

    _test('add to playlist asks the server for the playlists', (tester) async {
      await _open(tester);
      await tester.tap(find.byTooltip('Add to playlist'));
      await settleScreen(tester);
      expect(_requests.map((u) => u.path), contains('/playlists'));
    });

    _test('close pops the sheet', (tester) async {
      setPhone(tester);
      final h = _handler();
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => const FullPlayer(),
                ),
                child: const Text('open'),
              ),
            ),
          ),
          handler: h,
        ),
      );
      await tester.tap(find.text('open'));
      await settleScreen(tester);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(FullPlayer), findsOneWidget);
      await tester.tap(find.byTooltip('Close player'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(FullPlayer), findsNothing);
    });
  });

  group('E3: Up next', () {
    _test('shows the next song under the controls', (tester) async {
      await _open(tester, handler: _handler(playing: 1));
      final card = find.byKey(const Key('up-next-card'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.text('UP NEXT')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.textContaining('Song 2')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.textContaining('Artist 2')),
        findsOneWidget,
      );
    });

    _test('the card is 20 dp cornered with a 40 dp cover', (tester) async {
      await _open(tester, handler: _handler(playing: 1));
      final card = find.byKey(const Key('up-next-card'));
      final cover = find.descendant(
        of: card,
        matching: find.byType(TempoCover),
      );
      expect(tester.getSize(cover).width, 40);
      final deco = tester.widget<DecoratedBox>(card);
      expect(
        (deco.decoration as BoxDecoration).borderRadius,
        TempoTokens.radius.cardAll,
      );
    });

    _test('the main cover gives up 40 dp to make room', (tester) async {
      await _open(tester, handler: _handler(playing: 1));
      expect(
        tester.getSize(find.byKey(const Key('player-cover'))).width,
        328 - 40,
      );
    });

    _test('with shuffle on it follows the queue order, not the list order', (
      tester,
    ) async {
      final h = _handler(playing: 1, of: 3);
      // Shuffled queue: after song 1 comes song 3, then 2.
      h.upcomingOverride = [_t(3), _t(2)];
      await _open(tester, handler: h);
      (h.player as FakePlayer).setShuffle(true);
      await _pumpEvents(tester);
      final card = find.byKey(const Key('up-next-card'));
      expect(
        find.descendant(of: card, matching: find.textContaining('Song 3')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.textContaining('Song 2')),
        findsNothing,
      );
      expect(
        find.descendant(of: card, matching: find.text('UP NEXT · SHUFFLE ON')),
        findsOneWidget,
      );
    });

    _test('turning shuffle on when the song is last in the shuffled order '
        'swaps the card for the queue button', (tester) async {
      final h = _handler(playing: 1, of: 3);
      await _open(tester, handler: h);
      expect(find.byKey(const Key('up-next-card')), findsOneWidget);
      // Shuffled queue: song 1 plays last, so nothing comes after it.
      h.upcomingOverride = [];
      (h.player as FakePlayer).setShuffle(true);
      await _pumpEvents(tester);
      expect(find.byKey(const Key('up-next-card')), findsNothing);
      expect(find.byTooltip('Queue'), findsOneWidget);
    });

    _test('turning shuffle on at the last linear song shows the card for '
        'the song the shuffle plays next', (tester) async {
      final h = _handler(playing: 3, of: 3);
      await _open(tester, handler: h);
      expect(find.byKey(const Key('up-next-card')), findsNothing);
      // Shuffled queue: after song 3 comes song 1.
      h.upcomingOverride = [_t(1)];
      (h.player as FakePlayer).setShuffle(true);
      await _pumpEvents(tester);
      final card = find.byKey(const Key('up-next-card'));
      expect(
        find.descendant(of: card, matching: find.textContaining('Song 1')),
        findsOneWidget,
      );
    });

    _test(
      'at the end of the queue there is no card, and the queue button is back',
      (tester) async {
        await _open(tester, handler: _handler(playing: 3));
        expect(find.byKey(const Key('up-next-card')), findsNothing);
        expect(find.byTooltip('Queue'), findsOneWidget);
        expect(
          tester.getSize(find.byKey(const Key('player-cover'))).width,
          328,
        );
      },
    );

    _test('a one song queue has no card', (tester) async {
      await _open(tester, handler: _handler(playing: 1, of: 1));
      expect(find.byKey(const Key('up-next-card')), findsNothing);
    });

    _test('changes when the song changes', (tester) async {
      final h = _handler(playing: 1, of: 4);
      await _open(tester, handler: h);
      expect(
        find.descendant(
          of: find.byKey(const Key('up-next-card')),
          matching: find.textContaining('Song 2'),
        ),
        findsOneWidget,
      );
      final queue = [for (var i = 1; i <= 4; i++) _t(i)];
      h.nowPlaying(queue[1], queue: queue);
      await _pumpEvents(tester);
      expect(
        find.descendant(
          of: find.byKey(const Key('up-next-card')),
          matching: find.textContaining('Song 3'),
        ),
        findsOneWidget,
      );
    });

    _test('tapping the card opens the queue', (tester) async {
      await _open(tester, handler: _handler(playing: 1));
      await tester.ensureVisible(find.byKey(const Key('up-next-card')));
      await tester.tap(find.byKey(const Key('up-next-card')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(QueueSheet), findsOneWidget);
    });

    _test('a long title and artist are cut, not overflowing', (tester) async {
      final h = _handler(playing: 1);
      h.upcomingOverride = [
        _t(2, title: Edge.longTitle, artist: Edge.longArtist),
      ];
      await _open(tester, handler: h, textScale: 1.3);
      expect(tester.takeException(), isNull);
    });
  });

  group('Ask beside Up next', () {
    Finder ask() => find.byKey(const Key('ask-button'));

    _test('the Assistant is on: a 76 dp card with a sparkle and Ask', (
      tester,
    ) async {
      await _open(tester, handler: _handler(playing: 1), assistant: true);
      expect(ask(), findsOneWidget);
      expect(tester.getSize(ask()).width, 76);
      expect(
        find.descendant(of: ask(), matching: find.text('Ask')),
        findsOneWidget,
      );
      final sparkle = tester.widget<Icon>(
        find.descendant(
          of: ask(),
          matching: find.byIcon(Icons.auto_awesome_rounded),
        ),
      );
      expect(sparkle.color!.toARGB32(), 0xFF3FD6D3, reason: 'the accent');
      final deco = tester.widget<DecoratedBox>(
        find.descendant(of: ask(), matching: find.byType(DecoratedBox)).first,
      );
      expect(
        (deco.decoration as BoxDecoration).color,
        TempoTokens.colors.surface1,
        reason: 'a card, like Up next',
      );
      expect(
        (deco.decoration as BoxDecoration).borderRadius,
        TempoTokens.radius.cardAll,
      );
    });

    _test('it sits beside the card: 8 dp gap, same height, 16 dp margins', (
      tester,
    ) async {
      await _open(tester, handler: _handler(playing: 1), assistant: true);
      final card = tester.getRect(find.byKey(const Key('up-next-card')));
      final button = tester.getRect(ask());
      expect(button.left - card.right, 8);
      expect(button.right, 360 - TempoTokens.size.gutter);
      expect(card.left, TempoTokens.size.gutter);
      expect(button.top, card.top);
      expect(button.bottom, card.bottom);
    });

    _test('the target is at least 48 dp tall', (tester) async {
      await _open(tester, handler: _handler(playing: 1), assistant: true);
      expect(tester.getSize(ask()).height, greaterThanOrEqualTo(48));
    });

    _test('the Up next text still fits: title and artist are cut', (
      tester,
    ) async {
      final h = _handler(playing: 1);
      h.upcomingOverride = [
        _t(2, title: Edge.longTitle, artist: Edge.longArtist),
      ];
      await _open(tester, handler: h, assistant: true, textScale: 1.3);
      expect(tester.takeException(), isNull);
      final card = tester.getRect(find.byKey(const Key('up-next-card')));
      final button = tester.getRect(ask());
      expect(card.right, lessThanOrEqualTo(button.left));
    });

    _test('the Assistant is off: no button, Up next takes the full width', (
      tester,
    ) async {
      await _open(tester, handler: _handler(playing: 1));
      expect(ask(), findsNothing);
      final card = tester.getRect(find.byKey(const Key('up-next-card')));
      expect(card.width, 360 - 2 * TempoTokens.size.gutter);
    });

    _test('it is on a 320 dp phone at 1.3x without overflowing', (
      tester,
    ) async {
      await _open(
        tester,
        width: 320,
        height: 568,
        textScale: 1.3,
        handler: _handler(playing: 1, title: Edge.longTitle),
        assistant: true,
      );
      expect(tester.takeException(), isNull);
    });

    _test('landscape keeps it under the controls', (tester) async {
      await _open(
        tester,
        width: 800,
        height: 360,
        handler: _handler(playing: 1),
        assistant: true,
      );
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(ask());
      expect(ask(), findsOneWidget);
    });

    _test('at the end of the queue it sits beside the queue button', (
      tester,
    ) async {
      await _open(tester, handler: _handler(playing: 3), assistant: true);
      expect(find.byKey(const Key('up-next-card')), findsNothing);
      expect(ask(), findsOneWidget);
      final queue = tester.getRect(find.byTooltip('Queue'));
      expect(queue.right, lessThanOrEqualTo(tester.getRect(ask()).left));
      await tester.tap(find.byTooltip('Queue'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(QueueSheet), findsOneWidget);
    });

    _test('tapping it closes the player and says Ask was chosen', (
      tester,
    ) async {
      setPhone(tester);
      final h = _handler(playing: 1);
      PlayerExit? exit;
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  exit = await showModalBottomSheet<PlayerExit>(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (_) => const FullPlayer(),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
          handler: h,
          overrides: [
            assistantAvailabilityProvider.overrideWith(
              () => _Availability(true),
            ),
          ],
        ),
      );
      await tester.tap(find.text('open'));
      await settleScreen(tester);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(FullPlayer), findsOneWidget);
      await tester.tap(ask());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(FullPlayer), findsNothing);
      expect(exit, PlayerExit.ask);
    });

    _test('closing with the arrow says nothing was chosen', (tester) async {
      setPhone(tester);
      final h = _handler(playing: 1);
      PlayerExit? exit;
      var closed = false;
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  exit = await showModalBottomSheet<PlayerExit>(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (_) => const FullPlayer(),
                  );
                  closed = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
          handler: h,
          overrides: [
            assistantAvailabilityProvider.overrideWith(
              () => _Availability(true),
            ),
          ],
        ),
      );
      await tester.tap(find.text('open'));
      await settleScreen(tester);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byTooltip('Close player'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(closed, isTrue);
      expect(exit, isNull);
    });

    _test('a screen reader hears Ask as a button', (tester) async {
      final handle = tester.ensureSemantics();
      await _open(tester, handler: _handler(playing: 1), assistant: true);
      final node = tester.getSemantics(ask());
      expect(node.label, contains('Ask'));
      expect(node.flagsCollection.isButton, isTrue);
      handle.dispose();
    });
  });

  group('the queue button', () {
    _test('opens the queue sheet', (tester) async {
      await _open(tester, handler: _handler(playing: 3));
      await tester.tap(find.byTooltip('Queue'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(QueueSheet), findsOneWidget);
    });
  });

  group('long and international text, small screens, landscape', () {
    final texts = {
      'long': Edge.longTitle,
      'arabic': Edge.arabic,
      'hebrew': Edge.hebrew,
      'japanese': Edge.japanese,
      'emoji': Edge.emoji,
    };
    for (final scale in [1.0, 1.3]) {
      for (final e in texts.entries) {
        _test('${e.key} text at 360 dp, ${scale}x', (tester) async {
          await _open(
            tester,
            handler: _handler(
              playing: 1,
              title: e.value,
              artist: Edge.longArtist,
            ),
            textScale: scale,
          );
          expect(tester.takeException(), isNull);
        });
      }
    }

    _test('a 320 x 568 phone at 1.3x scrolls instead of overflowing', (
      tester,
    ) async {
      await _open(
        tester,
        width: 320,
        height: 568,
        textScale: 1.3,
        handler: _handler(playing: 1, title: Edge.longTitle),
      );
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -400));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    for (final scale in [1.0, 1.3]) {
      _test('landscape 800 x 360 at ${scale}x', (tester) async {
        await _open(
          tester,
          width: 800,
          height: 360,
          textScale: scale,
          handler: _handler(playing: 1, title: Edge.longTitle),
        );
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('seek-bar')), findsOneWidget);
      });
    }

    _test('nothing playing does not crash', (tester) async {
      await _open(tester, handler: FakeHandler());
      expect(tester.takeException(), isNull);
    });
  });

  group('E3: Up next follows repeat mode', () {
    FakePlayer loop(FakeHandler h) => h.player as FakePlayer;

    String? cardText(WidgetTester tester) {
      final card = find.byKey(const Key('up-next-card'));
      if (card.evaluate().isEmpty) return null;
      return find
          .descendant(of: card, matching: find.byType(Text))
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .join('|');
    }

    Finder cardHas(String text) => find.descendant(
      of: find.byKey(const Key('up-next-card')),
      matching: find.textContaining(text),
    );

    _test('repeat one shows the same song, not the next', (tester) async {
      final h = _handler(playing: 1, of: 3);
      loop(h).fakeLoop = LoopMode.one;
      await _open(tester, handler: h);
      expect(cardHas('Song 1'), findsOneWidget);
      expect(cardHas('Song 2'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const Key('up-next-card')),
          matching: find.text('UP NEXT · REPEAT ONE'),
        ),
        findsOneWidget,
      );
    });

    _test('repeat one on the last song still shows that song', (tester) async {
      final h = _handler(playing: 3, of: 3);
      loop(h).fakeLoop = LoopMode.one;
      await _open(tester, handler: h);
      expect(cardHas('Song 3'), findsOneWidget);
    });

    _test('repeat all on the last song shows the first song', (tester) async {
      final h = _handler(playing: 3, of: 3);
      loop(h).fakeLoop = LoopMode.all;
      await _open(tester, handler: h);
      expect(cardHas('Song 1'), findsOneWidget);
      expect(find.byTooltip('Queue'), findsNothing);
    });

    _test('repeat all before the last song shows the next song', (
      tester,
    ) async {
      final h = _handler(playing: 1, of: 3);
      loop(h).fakeLoop = LoopMode.all;
      await _open(tester, handler: h);
      expect(cardHas('Song 2'), findsOneWidget);
    });

    _test('repeat off on the last song has no card', (tester) async {
      await _open(tester, handler: _handler(playing: 3, of: 3));
      expect(find.byKey(const Key('up-next-card')), findsNothing);
      expect(find.byTooltip('Queue'), findsOneWidget);
    });

    _test('shuffle with repeat all shows what the shuffle plays next', (
      tester,
    ) async {
      final h = _handler(playing: 1, of: 3);
      h.upcomingOverride = [_t(3), _t(2)];
      loop(h).fakeLoop = LoopMode.all;
      loop(h).fakeShuffle = true;
      await _open(tester, handler: h);
      expect(cardHas('Song 3'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('up-next-card')),
          matching: find.text('UP NEXT · SHUFFLE ON'),
        ),
        findsOneWidget,
      );
    });

    _test('shuffle with repeat all at the end wraps to the shuffle start', (
      tester,
    ) async {
      final h = _handler(playing: 1, of: 3);
      h.upcomingOverride = [];
      h.wrapOverride = _t(2);
      loop(h).fakeLoop = LoopMode.all;
      loop(h).fakeShuffle = true;
      await _open(tester, handler: h);
      expect(cardHas('Song 2'), findsOneWidget);
      expect(cardHas('Song 1'), findsNothing);
    });

    _test('a one song queue: off none, one and all show the song', (
      tester,
    ) async {
      final h = _handler(playing: 1, of: 1);
      await _open(tester, handler: h);
      expect(find.byKey(const Key('up-next-card')), findsNothing);
      loop(h).setLoop(LoopMode.one);
      await _pumpEvents(tester);
      expect(cardHas('Song 1'), findsOneWidget);
      loop(h).setLoop(LoopMode.all);
      await _pumpEvents(tester);
      expect(cardHas('Song 1'), findsOneWidget);
      loop(h).setLoop(LoopMode.off);
      await _pumpEvents(tester);
      expect(find.byKey(const Key('up-next-card')), findsNothing);
    });

    _test('an empty queue has no card in any repeat mode', (tester) async {
      final h = FakeHandler();
      await _open(tester, handler: h);
      for (final mode in LoopMode.values) {
        loop(h).setLoop(mode);
        await _pumpEvents(tester);
        expect(find.byKey(const Key('up-next-card')), findsNothing);
      }
    });

    _test('toggling repeat while a song plays updates the card at once', (
      tester,
    ) async {
      final h = _handler(playing: 1, of: 3);
      await _open(tester, handler: h);
      expect(cardHas('Song 2'), findsOneWidget);
      loop(h).setLoop(LoopMode.one);
      await _pumpEvents(tester);
      expect(cardHas('Song 1'), findsOneWidget);
      loop(h).setLoop(LoopMode.all);
      await _pumpEvents(tester);
      expect(cardHas('Song 2'), findsOneWidget);
      loop(h).setLoop(LoopMode.off);
      await _pumpEvents(tester);
      expect(cardHas('Song 2'), findsOneWidget);
      expect(cardText(tester), contains('UP NEXT'));
    });

    _test('toggling repeat on the last song swaps the card in and out', (
      tester,
    ) async {
      final h = _handler(playing: 3, of: 3);
      await _open(tester, handler: h);
      expect(find.byKey(const Key('up-next-card')), findsNothing);
      loop(h).setLoop(LoopMode.all);
      await _pumpEvents(tester);
      expect(cardHas('Song 1'), findsOneWidget);
      loop(h).setLoop(LoopMode.off);
      await _pumpEvents(tester);
      expect(find.byKey(const Key('up-next-card')), findsNothing);
    });
  });
}
