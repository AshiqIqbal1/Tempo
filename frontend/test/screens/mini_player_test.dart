import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/full_player.dart';
import 'package:tempo/src/widgets/mini_player.dart';

import '../support/screen_harness.dart';

/// The mini player above the nav bar (S01 to S07 and S12 all carry it).
/// The Assistant as the server last reported it, so the full player offers
/// Ask without asking a server.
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
  double textScale = 1.0,
  double width = 360,
  bool playing = true,
  VoidCallback? onAsk,
  bool assistant = false,
}) async {
  setPhone(tester, width: width, textScale: textScale);
  final h = handler ?? FakeHandler();
  await tester.pumpWidget(
    host(
      Align(
        alignment: Alignment.bottomCenter,
        child: MiniPlayer(onAsk: onAsk),
      ),
      handler: h,
      overrides: [
        assistantAvailabilityProvider.overrideWith(
          () => _Availability(assistant),
        ),
      ],
    ),
  );
  await settleScreen(tester, rounds: 2);
  h.markPlaying(playing);
  await tester.pump(Duration.zero);
  await tester.pump(Duration.zero);
}

FakeHandler _playing({
  String title = 'Midnight Embers',
  String artist = 'Kaito Mori',
  String? accent = '#3FD6D3',
}) =>
    FakeHandler()
      ..nowPlaying(track(9, title: title, artist: artist, accent: accent));

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  testWidgets('shows nothing until something has played', (tester) async {
    await _open(tester);
    expect(tester.getSize(find.byType(MiniPlayer)).height, 0);
  });

  group('the card', () {
    testWidgets('title, artist and a 48 dp cover', (tester) async {
      await _open(tester, handler: _playing());
      expect(find.text('Midnight Embers'), findsOneWidget);
      expect(find.text('Kaito Mori'), findsOneWidget);
      final cover = find.byType(TempoCover);
      expect(tester.getSize(cover).width, 48);
      final image =
          tester.widget<Image>(find.byType(Image)).image as ResizeImage;
      expect(image.width, 96);
    });

    testWidgets('is the accent over the dark base, 20 dp cornered', (
      tester,
    ) async {
      await _open(tester, handler: _playing());
      final card = tester.widget<DecoratedBox>(
        find.byKey(const Key('mini-card')),
      );
      final deco = card.decoration as BoxDecoration;
      expect(
        deco.color,
        Color.alphaBlend(
          const Color(0xFF3FD6D3).withValues(alpha: TempoTokens.wash.tintMini),
          TempoTokens.colors.miniBase,
        ),
      );
      expect(deco.borderRadius, TempoTokens.radius.cardAll);
    });

    testWidgets('the fallback accent when the song has none', (tester) async {
      await _open(tester, handler: _playing(accent: null));
      final deco =
          tester
                  .widget<DecoratedBox>(find.byKey(const Key('mini-card')))
                  .decoration
              as BoxDecoration;
      expect(
        deco.color,
        Color.alphaBlend(
          const Color(0xFFFF5A36).withValues(alpha: TempoTokens.wash.tintMini),
          TempoTokens.colors.miniBase,
        ),
      );
    });

    testWidgets('has no devices button', (tester) async {
      await _open(tester, handler: _playing());
      expect(find.byIcon(Icons.devices_rounded), findsNothing);
    });

    testWidgets('a progress line follows the position', (tester) async {
      final h = _playing();
      await _open(tester, handler: h);
      (h.player as FakePlayer).positions.add(const Duration(minutes: 1));
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);
      final track = tester
          .getSize(find.byKey(const Key('mini-progress')))
          .width;
      final fill = tester.getSize(find.byKey(const Key('mini-progress-fill')));
      expect(fill.width, closeTo(track / 3, 1));
      expect(fill.height, 3);
    });

    testWidgets('no duration means an empty line, not a crash', (tester) async {
      final h = _playing();
      (h.player as FakePlayer).fakeDuration = null;
      await _open(tester, handler: h);
      expect(tester.takeException(), isNull);
    });
  });

  group('controls', () {
    testWidgets('play and pause is a 40 dp white circle', (tester) async {
      final h = _playing();
      await _open(tester, handler: h);
      final button = find.byKey(const Key('mini-play'));
      expect(tester.getSize(button).width, greaterThanOrEqualTo(40));
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      await tester.tap(button);
      expect(h.pauses, 1);
      h.markPlaying(false);
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);
      await tester.tap(button);
      expect(h.plays, 1);
    });

    testWidgets('next skips, with a 48 dp target', (tester) async {
      final h = _playing();
      await _open(tester, handler: h);
      final next = find.byTooltip('Next');
      expect(tester.getSize(next).width, greaterThanOrEqualTo(48));
      await tester.tap(next);
      expect(h.skipsNext, 1);
    });

    testWidgets('tapping the card opens the full player', (tester) async {
      await _open(tester, handler: _playing());
      await tester.tap(find.text('Midnight Embers'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(FullPlayer), findsOneWidget);
    });

    testWidgets('Ask in the full player closes it, then tells the shell', (
      tester,
    ) async {
      var asked = 0;
      await _open(
        tester,
        handler: _playing(),
        assistant: true,
        onAsk: () => asked++,
      );
      await tester.tap(find.text('Midnight Embers'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(FullPlayer), findsOneWidget);
      expect(asked, 0, reason: 'nothing yet, the player is still open');
      await tester.tap(find.byKey(const Key('ask-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(FullPlayer), findsNothing);
      expect(asked, 1);
    });

    testWidgets('closing the full player with the arrow does not ask', (
      tester,
    ) async {
      var asked = 0;
      await _open(
        tester,
        handler: _playing(),
        assistant: true,
        onAsk: () => asked++,
      );
      await tester.tap(find.text('Midnight Embers'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byTooltip('Close player'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(FullPlayer), findsNothing);
      expect(asked, 0);
    });

    testWidgets('announces itself to a screen reader', (tester) async {
      final handle = tester.ensureSemantics();
      await _open(tester, handler: _playing());
      expect(
        tester.getSemantics(find.byKey(const Key('mini-card'))).label,
        contains('Midnight Embers'),
      );
      handle.dispose();
    });
  });

  group('long and international text', () {
    final texts = [
      Edge.longTitle,
      Edge.arabic,
      Edge.hebrew,
      Edge.japanese,
      Edge.emoji,
    ];
    for (final scale in [1.0, 1.3]) {
      for (final text in texts) {
        testWidgets('"${text.substring(0, 10)}" at ${scale}x, 360 dp', (
          tester,
        ) async {
          await _open(
            tester,
            handler: _playing(title: text, artist: Edge.longArtist),
            textScale: scale,
          );
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('320 dp wide at 1.3x', (tester) async {
      await _open(
        tester,
        handler: _playing(title: Edge.longTitle, artist: Edge.longArtist),
        textScale: 1.3,
        width: 320,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
