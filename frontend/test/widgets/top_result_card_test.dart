import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/top_result_card.dart';
import 'package:tempo/src/widgets/track_row.dart';

import '../support/screen_harness.dart';

const _c = TempoTokens.colors;
const _t = TempoTokens.type;
const _z = TempoTokens.size;
const _r = TempoTokens.radius;
const _sp = TempoTokens.space;

const _card = Key('top-result');
const _play = Key('top-result-play');

Widget _app(
  Widget child, {
  Color? accent,
  bool pureBlack = false,
  TextDirection? direction,
}) => CoverImages(
  resolver: TestCovers.resolve,
  child: MaterialApp(
    theme: buildTempoTheme(accent: accent, pureBlack: pureBlack),
    builder: direction == null
        ? null
        : (context, app) =>
              Directionality(textDirection: direction, child: app!),
    home: Scaffold(body: child),
  ),
);

/// Puts [card] at the top of a phone, the width the Search page gives it
/// (the page gutter on each side) unless [gutter] says otherwise.
Future<void> _pump(
  WidgetTester tester,
  Widget card, {
  double width = 360,
  double scale = 1,
  double? gutter,
  Color? accent,
  bool pureBlack = false,
  TextDirection? direction,
}) async {
  setPhone(tester, width: width, textScale: scale);
  await tester.pumpWidget(
    _app(
      Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter ?? _z.gutter),
          child: card,
        ),
      ),
      accent: accent,
      pureBlack: pureBlack,
      direction: direction,
    ),
  );
}

TopResultCard _basic({
  String title = 'Night Swimmers',
  String subtitle = 'Kaito Mori · Midnight Tapes',
  String? coverUrl = 'http://x/a',
  String? coverAccent,
  bool playing = false,
  VoidCallback? onTap,
}) => TopResultCard(
  title: title,
  subtitle: subtitle,
  coverUrl: coverUrl,
  coverAccent: coverAccent,
  playing: playing,
  onTap: onTap,
);

Material _cardMaterial(WidgetTester tester) =>
    tester.widget<Material>(find.byKey(_card));

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  group('sizes', () {
    testWidgets('a 92 dp cover, a 48 dp round button, 14 dp padding', (
      tester,
    ) async {
      await _pump(tester, _basic(onTap: () {}));
      final card = tester.getRect(find.byKey(_card));
      final cover = tester.getRect(find.byType(TempoCover));
      final button = tester.getRect(find.byKey(_play));

      expect(cover.size, const Size.square(92));
      expect(button.size, const Size.square(48));
      expect(cover.left - card.left, 14);
      expect(card.right - button.right, 14);
      // The card is the cover plus the padding above and below it.
      expect(card.height, 92 + 2 * 14);
      expect(cover.top - card.top, 14);
    });

    testWidgets('the card takes the width it is given', (tester) async {
      await _pump(tester, _basic(onTap: () {}));
      expect(tester.getSize(find.byKey(_card)).width, 360 - 2 * _z.gutter);
    });

    testWidgets('a 16 dp gap sits between the cover and the text', (
      tester,
    ) async {
      await _pump(tester, _basic(onTap: () {}));
      final cover = tester.getRect(find.byType(TempoCover));
      final title = tester.getRect(find.text('Night Swimmers'));
      expect(title.left - cover.right, _sp.md);
    });

    testWidgets('the button and the text block are centred on the cover', (
      tester,
    ) async {
      await _pump(tester, _basic(onTap: () {}));
      final cover = tester.getRect(find.byType(TempoCover));
      expect(
        tester.getCenter(find.byKey(_play)).dy,
        closeTo(cover.center.dy, 0.5),
      );
      final top = tester.getRect(find.text('Night Swimmers')).top;
      final bottom = tester
          .getRect(find.text('Kaito Mori · Midnight Tapes'))
          .bottom;
      expect((top + bottom) / 2, closeTo(cover.center.dy, 1));
    });

    testWidgets('the title sits 2 dp above the artist line', (tester) async {
      await _pump(tester, _basic(onTap: () {}));
      final title = tester.getRect(find.text('Night Swimmers'));
      final sub = tester.getRect(find.text('Kaito Mori · Midnight Tapes'));
      expect(sub.top - title.bottom, 2);
    });

    testWidgets('the corners are the card radius, the cover has the thumb', (
      tester,
    ) async {
      await _pump(tester, _basic(onTap: () {}));
      final shape = _cardMaterial(tester).shape! as RoundedRectangleBorder;
      expect(shape.borderRadius, _r.cardAll);
      expect(_cardMaterial(tester).clipBehavior, isNot(Clip.none));
      final clip = tester.widget<ClipRRect>(
        find.descendant(
          of: find.byType(TempoCover),
          matching: find.byType(ClipRRect),
        ),
      );
      expect(clip.borderRadius, _r.thumbAll);
    });

    testWidgets('the card and the button are at least 48 dp to tap', (
      tester,
    ) async {
      await _pump(tester, _basic(onTap: () {}));
      final card = tester.getSize(find.byKey(_card));
      final button = tester.getSize(find.byKey(_play));
      expect(card.height, greaterThanOrEqualTo(_z.minTouch));
      expect(button.width, greaterThanOrEqualTo(_z.minTouch));
      expect(button.height, greaterThanOrEqualTo(_z.minTouch));
    });
  });

  group('colours and type come from the theme', () {
    testWidgets('the card is surface1, text and button follow the theme', (
      tester,
    ) async {
      await _pump(
        tester,
        _basic(onTap: () {}),
        accent: const Color(0xFF3FD6D3),
      );
      expect(_cardMaterial(tester).color, _c.surface1);

      final title = tester.widget<Text>(find.text('Night Swimmers')).style!;
      expect(title.color, _c.text);
      expect(title.fontSize, _t.titleMedium.fontSize);
      expect(title.height, _t.titleMedium.height);
      expect(title.fontFamily, 'Space Grotesk');

      final sub = tester
          .widget<Text>(find.text('Kaito Mori · Midnight Tapes'))
          .style!;
      expect(sub.color, _c.textSecondary);
      expect(sub.fontSize, _t.bodySmall.fontSize);

      final fill = tester.widget<Material>(
        find.descendant(of: find.byKey(_play), matching: find.byType(Material)),
      );
      expect(fill.color, const Color(0xFF3FD6D3));
      final icon = tester.widget<Icon>(find.byIcon(Icons.play_arrow_rounded));
      expect(icon.color, onColorFor(const Color(0xFF3FD6D3)));
    });

    testWidgets('the pure black palette gives its own surface', (tester) async {
      await _pump(tester, _basic(onTap: () {}), pureBlack: true);
      expect(_cardMaterial(tester).color, TempoTokens.colorsPureBlack.surface1);
      expect(
        tester.widget<Text>(find.text('Night Swimmers')).style!.color,
        TempoTokens.colorsPureBlack.text,
      );
    });

    testWidgets('the title is one line, the artist line up to two', (
      tester,
    ) async {
      await _pump(tester, _basic(onTap: () {}));
      final title = tester.widget<Text>(find.text('Night Swimmers'));
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
      final sub = tester.widget<Text>(find.text('Kaito Mori · Midnight Tapes'));
      expect(sub.maxLines, 2);
      expect(sub.overflow, TextOverflow.ellipsis);
    });

    testWidgets('no blur or image filter anywhere', (tester) async {
      await _pump(tester, _basic(onTap: () {}, playing: true));
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
    });
  });

  group('playing', () {
    testWidgets('the playing card has an accent title and the bars', (
      tester,
    ) async {
      await _pump(
        tester,
        _basic(playing: true, onTap: () {}),
        accent: const Color(0xFF3FD6D3),
      );
      expect(
        tester.widget<Text>(find.text('Night Swimmers')).style!.color,
        const Color(0xFF3FD6D3),
      );
      expect(find.byType(NowPlayingBars), findsOneWidget);
      // The bars come before the artist line.
      expect(
        tester.getRect(find.byType(NowPlayingBars)).right,
        lessThanOrEqualTo(
          tester.getRect(find.text('Kaito Mori · Midnight Tapes')).left,
        ),
      );
    });

    testWidgets('the artist line is still the secondary colour', (
      tester,
    ) async {
      await _pump(tester, _basic(playing: true, onTap: () {}));
      expect(
        tester
            .widget<Text>(find.text('Kaito Mori · Midnight Tapes'))
            .style!
            .color,
        _c.textSecondary,
      );
    });

    testWidgets('the button keeps its play icon while playing', (tester) async {
      await _pump(tester, _basic(playing: true, onTap: () {}));
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
      expect(find.byIcon(Icons.pause_rounded), findsNothing);
    });

    testWidgets('a card that is not playing has plain text and no bars', (
      tester,
    ) async {
      await _pump(tester, _basic(onTap: () {}));
      expect(
        tester.widget<Text>(find.text('Night Swimmers')).style!.color,
        _c.text,
      );
      expect(find.byType(NowPlayingBars), findsNothing);
    });

    testWidgets('a two line artist with the bars stays inside the card', (
      tester,
    ) async {
      await _pump(
        tester,
        _basic(subtitle: Edge.longArtist, playing: true, onTap: () {}),
        scale: 1.3,
      );
      expect(tester.takeException(), isNull);
      final card = tester.getRect(find.byKey(_card));
      expect(
        tester.getRect(find.text(Edge.longArtist)).bottom,
        lessThanOrEqualTo(card.bottom),
      );
    });
  });

  group('taps', () {
    testWidgets('a tap on the card calls onTap once', (tester) async {
      var taps = 0;
      await _pump(tester, _basic(onTap: () => taps++));
      await tester.tap(find.byKey(_card));
      expect(taps, 1);
    });

    testWidgets('a tap on the cover or on the text calls onTap once each', (
      tester,
    ) async {
      var taps = 0;
      await _pump(tester, _basic(onTap: () => taps++));
      await tester.tap(find.byType(TempoCover));
      expect(taps, 1);
      await tester.tap(find.text('Night Swimmers'));
      expect(taps, 2);
      await tester.tap(find.text('Kaito Mori · Midnight Tapes'));
      expect(taps, 3);
    });

    testWidgets('a tap on the play button calls onTap once, not twice', (
      tester,
    ) async {
      var taps = 0;
      await _pump(tester, _basic(onTap: () => taps++));
      await tester.tap(find.byKey(_play));
      expect(taps, 1);
    });

    testWidgets('the whole card is the target, edge to edge', (tester) async {
      var taps = 0;
      await _pump(tester, _basic(onTap: () => taps++));
      final card = tester.getRect(find.byKey(_card));
      // The padding, and every side, not only the cover and the text.
      await tester.tapAt(card.centerLeft + const Offset(2, 0));
      await tester.tapAt(card.centerRight - const Offset(2, 0));
      await tester.tapAt(card.topCenter + const Offset(0, 2));
      await tester.tapAt(card.bottomCenter - const Offset(0, 2));
      expect(taps, 4);
    });

    testWidgets('without onTap nothing happens and nothing throws', (
      tester,
    ) async {
      await _pump(tester, _basic());
      await tester.tap(find.byKey(_card));
      await tester.tap(find.byKey(_play));
      expect(tester.takeException(), isNull);
    });

    testWidgets('taps still land at 1.3x text', (tester) async {
      var taps = 0;
      await _pump(tester, _basic(onTap: () => taps++), scale: 1.3);
      await tester.tap(find.byKey(_play));
      await tester.tap(find.byKey(_card));
      expect(taps, 2);
    });
  });

  group('text that is hard to lay out', () {
    testWidgets('a very long title and artist are cut, not overflowed', (
      tester,
    ) async {
      await _pump(
        tester,
        _basic(title: Edge.longTitle, subtitle: Edge.longArtist, onTap: () {}),
      );
      expect(tester.takeException(), isNull);
      final title = tester.widget<Text>(find.text(Edge.longTitle));
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
      final sub = tester.widget<Text>(find.text(Edge.longArtist));
      expect(sub.maxLines, 2);
      expect(sub.overflow, TextOverflow.ellipsis);
      // The button is not squeezed or pushed out.
      expect(tester.getSize(find.byKey(_play)), const Size.square(48));
      final card = tester.getRect(find.byKey(_card));
      expect(card.right - tester.getRect(find.byKey(_play)).right, 14);
    });

    testWidgets('a long title alone keeps the card at its usual height', (
      tester,
    ) async {
      await _pump(tester, _basic(title: Edge.longTitle, onTap: () {}));
      expect(tester.getSize(find.byKey(_card)).height, 92 + 2 * 14);
    });

    testWidgets('a long artist at 1.3x grows the card instead of clipping', (
      tester,
    ) async {
      await _pump(
        tester,
        _basic(title: Edge.longTitle, subtitle: Edge.longArtist, onTap: () {}),
        scale: 1.3,
      );
      expect(tester.takeException(), isNull);
      final card = tester.getRect(find.byKey(_card));
      expect(card.height, greaterThanOrEqualTo(92 + 2 * 14));
      for (final f in [find.text(Edge.longTitle), find.text(Edge.longArtist)]) {
        final r = tester.getRect(f);
        expect(r.top, greaterThanOrEqualTo(card.top + 14));
        expect(r.bottom, lessThanOrEqualTo(card.bottom - 14));
      }
    });

    for (final s in [Edge.arabic, Edge.hebrew, Edge.japanese, Edge.emoji]) {
      testWidgets('lays out "$s" at 1.3x without overflow', (tester) async {
        await _pump(
          tester,
          _basic(title: s, subtitle: s, onTap: () {}, playing: true),
          scale: 1.3,
        );
        expect(tester.takeException(), isNull);
        expect(find.text(s), findsNWidgets(2));
      });
    }

    testWidgets('right-to-left puts the cover on the right, button left', (
      tester,
    ) async {
      await _pump(
        tester,
        _basic(title: Edge.arabic, subtitle: Edge.hebrew, onTap: () {}),
        direction: TextDirection.rtl,
      );
      expect(tester.takeException(), isNull);
      final card = tester.getRect(find.byKey(_card));
      final cover = tester.getRect(find.byType(TempoCover));
      final button = tester.getRect(find.byKey(_play));
      final title = tester.getRect(find.text(Edge.arabic));
      expect(card.right - cover.right, 14);
      expect(button.left - card.left, 14);
      expect(title.right, lessThanOrEqualTo(cover.left));
      expect(title.left, greaterThanOrEqualTo(button.right));
    });

    for (final w in [320.0, 360.0]) {
      for (final s in [1.0, 1.3]) {
        testWidgets('fits at ${w.toInt()} dp wide and ${s}x text', (
          tester,
        ) async {
          await _pump(
            tester,
            _basic(
              title: Edge.longTitle,
              subtitle: Edge.longArtist,
              playing: true,
              onTap: () {},
            ),
            width: w,
            scale: s,
          );
          expect(tester.takeException(), isNull);
          final card = tester.getRect(find.byKey(_card));
          expect(card.left, _z.gutter);
          expect(card.right, w - _z.gutter);
          expect(
            tester.getRect(find.byKey(_play)).right,
            lessThanOrEqualTo(card.right),
          );
        });
      }
    }

    testWidgets('fits full width at 1.3x with no page gutter', (tester) async {
      await _pump(
        tester,
        _basic(title: Edge.longTitle, subtitle: Edge.longArtist, onTap: () {}),
        scale: 1.3,
        gutter: 0,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('the cover', () {
    testWidgets('a missing cover keeps the accent tile and a note', (
      tester,
    ) async {
      await _pump(
        tester,
        _basic(coverUrl: null, coverAccent: '#3FD6D3', onTap: () {}),
      );
      final tile = find.byKey(const Key('cover-placeholder'));
      expect(tile, findsOneWidget);
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      final g =
          (tester.widget<DecoratedBox>(tile).decoration as BoxDecoration)
                  .gradient!
              as LinearGradient;
      expect(
        g.colors.first,
        Color.alphaBlend(
          const Color(
            0xFF3FD6D3,
          ).withValues(alpha: TempoTokens.wash.coverTileTop),
          _c.bg,
        ),
      );
      expect(tester.getSize(find.byType(TempoCover)), const Size.square(92));
    });

    testWidgets('a cover that fails to load keeps the tile too', (
      tester,
    ) async {
      await _pump(
        tester,
        _basic(coverUrl: 'http://x/missing', coverAccent: '#3FD6D3'),
      );
      await TestCovers.settle(tester);
      expect(find.byKey(const Key('cover-placeholder')), findsOneWidget);
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a cover with art shows the image once it has decoded', (
      tester,
    ) async {
      await _pump(tester, _basic(onTap: () {}));
      await TestCovers.settle(tester);
      await tester.pump(TempoTokens.motion.coverFade);
      await tester.pump();
      expect(find.byType(Image), findsOneWidget);
      expect(find.byKey(const Key('cover-placeholder')), findsNothing);
    });
  });

  group('semantics', () {
    testWidgets('one button labelled with the title and the artist line', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, _basic(onTap: () {}));
      expect(
        find.bySemanticsLabel('Night Swimmers, Kaito Mori · Midnight Tapes'),
        findsOneWidget,
      );
      expect(
        tester.getSemantics(find.byKey(_card)),
        isSemantics(
          label: 'Night Swimmers, Kaito Mori · Midnight Tapes',
          isButton: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('the play button is not announced a second time', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, _basic(onTap: () {}));
      expect(find.bySemanticsLabel('Play'), findsNothing);
      expect(find.bySemanticsLabel('Night Swimmers'), findsNothing);
      expect(find.bySemanticsLabel(RegExp('Night Swimmers')), findsOneWidget);
      handle.dispose();
    });

    testWidgets('the playing card is announced as selected', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, _basic(playing: true, onTap: () {}));
      expect(
        tester.getSemantics(find.byKey(_card)),
        isSemantics(
          label: 'Night Swimmers, Kaito Mori · Midnight Tapes',
          isButton: true,
          isSelected: true,
        ),
      );
      handle.dispose();
    });
  });

  group('PlayFab size', () {
    testWidgets('stays 56 dp with a 30 dp icon when no size is given', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(_app(Center(child: PlayFab(onPressed: () {}))));
      expect(tester.getSize(find.byType(PlayFab)), Size.square(_z.fab));
      expect(
        tester.widget<Icon>(find.byIcon(Icons.play_arrow_rounded)).size,
        _z.iconMedium,
      );
    });

    testWidgets('a smaller button scales its icon down with it', (
      tester,
    ) async {
      setPhone(tester);
      var taps = 0;
      await tester.pumpWidget(
        _app(Center(child: PlayFab(size: 48, onPressed: () => taps++))),
      );
      expect(tester.getSize(find.byType(PlayFab)), const Size.square(48));
      final icon = tester.widget<Icon>(find.byIcon(Icons.play_arrow_rounded));
      expect(icon.size, lessThan(_z.iconMedium));
      expect(icon.size, greaterThan(_z.icon));
      await tester.tap(find.byType(PlayFab));
      expect(taps, 1);
    });

    testWidgets('keeps its Play label at any size', (tester) async {
      final handle = tester.ensureSemantics();
      setPhone(tester);
      await tester.pumpWidget(
        _app(Center(child: PlayFab(size: 48, onPressed: () {}))),
      );
      expect(find.bySemanticsLabel('Play'), findsOneWidget);
      handle.dispose();
    });
  });
}
