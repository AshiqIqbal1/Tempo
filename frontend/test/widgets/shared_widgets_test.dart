import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:frontend/src/widgets/cover.dart';
import 'package:frontend/src/widgets/nav_bar.dart';
import 'package:frontend/src/widgets/page_header.dart';
import 'package:frontend/src/widgets/section_header.dart';
import 'package:frontend/src/widgets/state_view.dart';
import 'package:frontend/src/widgets/track_row.dart';
import 'package:frontend/src/widgets/wash.dart';

import '../support/screen_harness.dart';

Widget _app(
  Widget child, {
  Color? accent,
  bool motion = true,
  bool systemReduceMotion = false,
}) => CoverImages(
  resolver: TestCovers.resolve,
  child: MaterialApp(
    theme: buildTempoTheme(accent: accent, motion: motion),
    builder: (context, app) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(disableAnimations: systemReduceMotion),
      child: app!,
    ),
    home: Scaffold(body: child),
  ),
);

ImageProvider _imageOf(WidgetTester tester) =>
    tester.widget<Image>(find.byType(Image).first).image;

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  // The image cache is global: a cover decoded by an earlier test would
  // arrive synchronously and never show its loading tile.
  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  group('TempoCover decodes at the displayed size', () {
    testWidgets('a 150 dp cover at 2x decodes 300 px wide', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(const Center(child: TempoCover(url: 'http://x/a', size: 150))),
      );
      final image = _imageOf(tester);
      expect(image, isA<ResizeImage>());
      final r = image as ResizeImage;
      expect(r.width, 300);
      expect(r.allowUpscaling, isFalse);
    });

    testWidgets('the decode size follows the device pixel ratio', (
      tester,
    ) async {
      setPhone(tester, dpr: 3);
      await tester.pumpWidget(
        _app(const Center(child: TempoCover(url: 'http://x/a', size: 52))),
      );
      expect((_imageOf(tester) as ResizeImage).width, 156);
    });

    testWidgets('a cover that fills its parent decodes at the laid-out width', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const Center(
            child: SizedBox(
              width: 173,
              height: 173,
              child: TempoCover(url: 'http://x/a'),
            ),
          ),
        ),
      );
      expect((_imageOf(tester) as ResizeImage).width, 346);
    });

    testWidgets('a full-width player cover never decodes more than it shows', (
      tester,
    ) async {
      setPhone(tester, width: 360, dpr: 2.625);
      await tester.pumpWidget(
        _app(
          const Center(
            child: SizedBox(
              width: 328,
              height: 328,
              child: TempoCover(url: 'http://x/a'),
            ),
          ),
        ),
      );
      final px = (_imageOf(tester) as ResizeImage).width!;
      expect(px, lessThanOrEqualTo((328 * 2.625).ceil()));
      expect(px, greaterThanOrEqualTo((328 * 2.625).floor()));
    });

    testWidgets('paints the image once it has decoded', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(const Center(child: TempoCover(url: 'http://x/a', size: 100))),
      );
      await TestCovers.settle(tester);
      expect(find.byIcon(Icons.music_note_rounded), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('E1: a cover shows its accent until the image arrives', () {
    const fallback = 0xFFFF5A36;

    Color tileColor(WidgetTester tester, {required bool top}) {
      final box = tester.widget<DecoratedBox>(
        find.byKey(const Key('cover-placeholder')),
      );
      final g = (box.decoration as BoxDecoration).gradient! as LinearGradient;
      return top ? g.colors.first : g.colors.last;
    }

    Color over(Color accent, double alpha) => Color.alphaBlend(
      accent.withValues(alpha: alpha),
      TempoTokens.colors.bg,
    );

    testWidgets('the loading tile is the cover accent over the page', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const Center(
            child: TempoCover(url: 'http://x/a', size: 100, accent: '#3FD6D3'),
          ),
        ),
      );
      // First frame: the image has not decoded yet.
      expect(find.byKey(const Key('cover-placeholder')), findsOneWidget);
      const accent = Color(0xFF3FD6D3);
      expect(
        tileColor(tester, top: true),
        over(accent, TempoTokens.wash.coverTileTop),
      );
      expect(
        tileColor(tester, top: false),
        over(accent, TempoTokens.wash.coverTileBottom),
      );
      await TestCovers.settle(tester);
    });

    testWidgets('with no accent from the server the tile is the fallback', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(const Center(child: TempoCover(url: 'http://x/a', size: 100))),
      );
      expect(
        tileColor(tester, top: true),
        over(const Color(fallback), TempoTokens.wash.coverTileTop),
      );
      await TestCovers.settle(tester);
    });

    testWidgets('a malformed, grey or black accent also gives the fallback', (
      tester,
    ) async {
      for (final bad in ['teal', '#12', '#808080', '#000000', '']) {
        setPhone(tester);
        await tester.pumpWidget(
          _app(
            Center(
              child: TempoCover(url: 'http://x/$bad', size: 100, accent: bad),
            ),
          ),
        );
        expect(
          tileColor(tester, top: true),
          over(const Color(fallback), TempoTokens.wash.coverTileTop),
          reason: 'accent "$bad"',
        );
        await TestCovers.settle(tester);
      }
    });

    testWidgets('a dark accent is lightened like everywhere else', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const Center(
            child: TempoCover(url: 'http://x/a', size: 100, accent: '#1B2A6B'),
          ),
        ),
      );
      final lifted = resolveAccent('#1B2A6B').color;
      expect(lifted, isNot(const Color(0xFF1B2A6B)));
      expect(
        tileColor(tester, top: true),
        over(lifted, TempoTokens.wash.coverTileTop),
      );
      await TestCovers.settle(tester);
    });

    testWidgets('the image fades in over the tile, then the tile is gone', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const Center(
            child: TempoCover(url: 'http://x/a', size: 100, accent: '#3FD6D3'),
          ),
        ),
      );
      expect(find.byKey(const Key('cover-placeholder')), findsOneWidget);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump();
      // The first decoded frame has landed: the fade has begun.
      final fade = tester.widget<Opacity>(find.byKey(const Key('cover-fade')));
      expect(fade.opacity, lessThan(1));
      expect(find.byKey(const Key('cover-placeholder')), findsOneWidget);
      await tester.pump(TempoTokens.motion.coverFade);
      await tester.pump();
      expect(find.byKey(const Key('cover-placeholder')), findsNothing);
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('with Motion off the image replaces the tile at once', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const Center(
            child: TempoCover(url: 'http://x/a', size: 100, accent: '#3FD6D3'),
          ),
          motion: false,
        ),
      );
      expect(find.byKey(const Key('cover-placeholder')), findsOneWidget);
      await TestCovers.settle(tester);
      expect(find.byKey(const Key('cover-fade')), findsNothing);
      expect(find.byKey(const Key('cover-placeholder')), findsNothing);
    });

    testWidgets('Remove animations in system settings also skips the fade', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const Center(
            child: TempoCover(url: 'http://x/a', size: 100, accent: '#3FD6D3'),
          ),
          systemReduceMotion: true,
        ),
      );
      await TestCovers.settle(tester);
      expect(find.byKey(const Key('cover-fade')), findsNothing);
      expect(find.byKey(const Key('cover-placeholder')), findsNothing);
    });

    testWidgets('a failed download keeps the accent tile with a note icon', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const Center(
            child: TempoCover(
              url: 'http://x/missing',
              size: 100,
              accent: '#3FD6D3',
            ),
          ),
        ),
      );
      await TestCovers.settle(tester);
      expect(find.byKey(const Key('cover-placeholder')), findsOneWidget);
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(
        tileColor(tester, top: true),
        over(const Color(0xFF3FD6D3), TempoTokens.wash.coverTileTop),
      );
    });

    testWidgets('a row passes its track accent to the cover', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const TrackRow(
            title: 'Song',
            coverUrl: 'http://x/a',
            coverAccent: '#3FD6D3',
          ),
        ),
      );
      expect(
        tileColor(tester, top: true),
        over(const Color(0xFF3FD6D3), TempoTokens.wash.coverTileTop),
      );
      await TestCovers.settle(tester);
    });
  });

  group('TempoCover with no usable art', () {
    testWidgets('a missing url shows the placeholder', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(const Center(child: TempoCover(url: null, size: 100))),
      );
      expect(find.byKey(const Key('cover-placeholder')), findsOneWidget);
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('an empty url shows the placeholder', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(const Center(child: TempoCover(url: '', size: 100))),
      );
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
    });

    testWidgets('an image that fails to load shows the placeholder', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const Center(child: TempoCover(url: 'http://x/missing', size: 100)),
        ),
      );
      await TestCovers.settle(tester);
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tiny cover still fits its placeholder icon', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(const Center(child: TempoCover(url: null, size: 12))),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a circular cover clips to an oval', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const Center(
            child: TempoCover(url: 'http://x/a', size: 72, circle: true),
          ),
        ),
      );
      expect(find.byType(ClipOval), findsOneWidget);
    });
  });

  group('AccentWash is a gradient from the accent, never blurred art', () {
    Iterable<LinearGradient> gradients(WidgetTester tester) => tester
        .widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .map((d) => d.decoration)
        .whereType<BoxDecoration>()
        .map((d) => d.gradient)
        .whereType<LinearGradient>();

    testWidgets('the header wash starts at the accent and fades out', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const AccentWash.header(child: SizedBox.expand()),
          accent: const Color(0xFF3FD6D3),
        ),
      );
      final g = gradients(tester).single;
      expect(g.colors.first.toARGB32() & 0xFFFFFF, 0x3FD6D3);
      expect(g.colors.first.a, greaterThan(0.2));
      expect(g.colors.last.a, 0);
      expect(g.begin, Alignment.topCenter);
      expect(g.end, Alignment.bottomCenter);
    });

    testWidgets('the player wash runs accent, dimmer accent, background', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const AccentWash.player(child: SizedBox.expand()),
          accent: const Color(0xFFFF7A64),
        ),
      );
      final g = gradients(tester).single;
      expect(g.colors.length, 3);
      // Stronger at the top than in the middle, ending on the page colour.
      expect(
        Color.alphaBlend(g.colors[0], TempoTokens.colors.bg).r,
        greaterThan(Color.alphaBlend(g.colors[1], TempoTokens.colors.bg).r),
      );
      expect(g.colors.last.toARGB32(), TempoTokens.colors.bg.toARGB32());
    });

    testWidgets('no blur or image filter anywhere in the wash', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(const AccentWash.player(child: SizedBox.expand())),
      );
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('re-tints when the accent changes', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          const AccentWash.header(child: SizedBox.expand()),
          accent: const Color(0xFF3FD6D3),
        ),
      );
      await tester.pumpWidget(
        _app(
          const AccentWash.header(child: SizedBox.expand()),
          accent: const Color(0xFFFFB627),
        ),
      );
      // MaterialApp glides between themes; let it arrive.
      await tester.pump(const Duration(seconds: 1));
      expect(
        gradients(tester).single.colors.first.toARGB32() & 0xFFFFFF,
        0xFFB627,
      );
    });
  });

  group('TrackRow', () {
    Future<void> pump(
      WidgetTester tester,
      Widget row, {
      double width = 360,
      double scale = 1,
    }) async {
      setPhone(tester, width: width, textScale: scale);
      await tester.pumpWidget(
        _app(Align(alignment: Alignment.topCenter, child: row)),
      );
    }

    testWidgets('shows title, subtitle and a 52 dp cover', (tester) async {
      await pump(
        tester,
        const TrackRow(
          title: 'Night Swimmers',
          subtitle: 'Kaito Mori',
          coverUrl: 'http://x/a',
        ),
      );
      expect(find.text('Night Swimmers'), findsOneWidget);
      expect(find.text('Kaito Mori'), findsOneWidget);
      expect(
        tester.getSize(find.byType(TempoCover)),
        Size.square(TempoTokens.size.rowCover),
      );
      expect(
        tester.getSize(find.byType(TrackRow)).height,
        greaterThanOrEqualTo(TempoTokens.size.rowHeight),
      );
    });

    testWidgets('a very long title and artist are cut with an ellipsis', (
      tester,
    ) async {
      await pump(
        tester,
        TrackRow(
          title: Edge.longTitle,
          subtitle: Edge.longArtist,
          coverUrl: 'http://x/a',
          trailing: const Icon(Icons.more_vert_rounded),
        ),
      );
      expect(tester.takeException(), isNull);
      final title = tester.widget<Text>(find.text(Edge.longTitle));
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
      final sub = tester.widget<Text>(find.text(Edge.longArtist));
      expect(sub.overflow, TextOverflow.ellipsis);
    });

    testWidgets('right-to-left, CJK and emoji text lay out without overflow', (
      tester,
    ) async {
      for (final s in [Edge.arabic, Edge.hebrew, Edge.japanese, Edge.emoji]) {
        await pump(
          tester,
          TrackRow(title: s, subtitle: s, coverUrl: 'http://x/a'),
          scale: 1.3,
        );
        expect(tester.takeException(), isNull, reason: s);
        expect(find.text(s), findsNWidgets(2));
      }
    });

    testWidgets('fits at 320 dp wide and 1.3x text', (tester) async {
      await pump(
        tester,
        TrackRow(
          title: Edge.longTitle,
          subtitle: Edge.longArtist,
          coverUrl: 'http://x/a',
          trailing: const Icon(Icons.drag_handle_rounded),
        ),
        width: 320,
        scale: 1.3,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('grows instead of clipping at a large font scale', (
      tester,
    ) async {
      await pump(
        tester,
        const TrackRow(
          title: 'Title',
          subtitle: 'Artist',
          coverUrl: 'http://x/a',
        ),
        scale: 2,
      );
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(TrackRow)).height,
        greaterThanOrEqualTo(TempoTokens.size.rowHeight),
      );
    });

    testWidgets('the playing row uses the accent and shows the bars', (
      tester,
    ) async {
      await pump(
        tester,
        const TrackRow(
          title: 'Playing',
          subtitle: 'Artist',
          coverUrl: 'http://x/a',
          playing: true,
        ),
      );
      final style = tester.widget<Text>(find.text('Playing')).style!;
      expect(style.color, TempoTokens.colors.fallbackAccent);
      expect(find.byType(NowPlayingBars), findsOneWidget);
    });

    testWidgets('a row that is not playing is plain text colour', (
      tester,
    ) async {
      await pump(
        tester,
        const TrackRow(
          title: 'Idle',
          subtitle: 'Artist',
          coverUrl: 'http://x/a',
        ),
      );
      expect(
        tester.widget<Text>(find.text('Idle')).style!.color,
        TempoTokens.colors.text,
      );
      expect(find.byType(NowPlayingBars), findsNothing);
    });

    testWidgets('a numbered row shows the number, or the bars when playing', (
      tester,
    ) async {
      await pump(
        tester,
        const TrackRow(title: 'One', subtitle: 'A', number: 1),
      );
      expect(find.text('1'), findsOneWidget);
      expect(find.byType(TempoCover), findsNothing);
      await pump(
        tester,
        const TrackRow(title: 'One', subtitle: 'A', number: 1, playing: true),
      );
      expect(find.text('1'), findsNothing);
      expect(find.byType(NowPlayingBars), findsOneWidget);
    });

    testWidgets('taps and long presses reach the callbacks', (tester) async {
      var taps = 0, longs = 0;
      await pump(
        tester,
        TrackRow(
          title: 'T',
          subtitle: 'A',
          coverUrl: 'http://x/a',
          onTap: () => taps++,
          onLongPress: () => longs++,
        ),
      );
      await tester.tap(find.byType(TrackRow));
      await tester.longPress(find.byType(TrackRow));
      expect([taps, longs], [1, 1]);
    });

    testWidgets('has no subtitle line when there is none', (tester) async {
      await pump(tester, const TrackRow(title: 'Only title', number: 3));
      expect(tester.takeException(), isNull);
    });

    testWidgets('exposes one semantic node with the title and artist', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pump(
        tester,
        TrackRow(
          title: 'Night Swimmers',
          subtitle: 'Kaito Mori',
          coverUrl: 'http://x/a',
          onTap: () {},
        ),
      );
      expect(
        find.bySemanticsLabel(RegExp('Night Swimmers.*Kaito Mori')),
        findsOneWidget,
      );
      handle.dispose();
    });
  });

  group('TempoNavBar', () {
    const items = [
      TempoNavItem(
        label: 'Library',
        icon: Icons.library_music_outlined,
        selectedIcon: Icons.library_music_rounded,
      ),
      TempoNavItem(
        label: 'Search',
        icon: Icons.search_rounded,
        selectedIcon: Icons.search_rounded,
      ),
      TempoNavItem(
        label: 'Playlists',
        icon: Icons.queue_music_outlined,
        selectedIcon: Icons.queue_music_rounded,
      ),
      TempoNavItem(
        label: 'Settings',
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings_rounded,
      ),
    ];

    Future<void> pump(
      WidgetTester tester,
      int selected, {
      double width = 360,
      double scale = 1,
      ValueChanged<int>? onSelected,
    }) async {
      setPhone(tester, width: width, textScale: scale);
      await tester.pumpWidget(
        _app(
          Align(
            alignment: Alignment.bottomCenter,
            child: TempoNavBar(
              items: items,
              selectedIndex: selected,
              onSelected: onSelected ?? (_) {},
            ),
          ),
        ),
      );
    }

    testWidgets('only the selected item shows its label', (tester) async {
      await pump(tester, 2);
      expect(find.text('Playlists'), findsOneWidget);
      expect(find.text('Library'), findsNothing);
      expect(find.text('Search'), findsNothing);
    });

    testWidgets('the selected pill is the accent with on-accent text', (
      tester,
    ) async {
      await pump(tester, 0);
      final pill = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byType(TempoNavBar),
              matching: find.byKey(const Key('nav-selected-pill')),
            )
            .first,
      );
      expect(
        (pill.decoration as BoxDecoration).color,
        TempoTokens.colors.fallbackAccent,
      );
      expect(
        tester.widget<Text>(find.text('Library')).style!.color,
        TempoTokens.colors.onAccentDark,
      );
    });

    testWidgets('is 64 dp tall with the token radius', (tester) async {
      await pump(tester, 0);
      expect(
        tester.getSize(find.byType(TempoNavBar)).height,
        TempoTokens.size.navHeight,
      );
    });

    testWidgets('tapping an item selects it', (tester) async {
      int? picked;
      await pump(tester, 0, onSelected: (i) => picked = i);
      await tester.tap(find.byIcon(Icons.settings_outlined));
      expect(picked, 3);
    });

    testWidgets('every item is at least 48 dp wide and tall to tap', (
      tester,
    ) async {
      await pump(tester, 1);
      for (final icon in [
        Icons.library_music_outlined,
        Icons.queue_music_outlined,
        Icons.settings_outlined,
      ]) {
        final target = find.ancestor(
          of: find.byIcon(icon),
          matching: find.byKey(const Key('nav-item')),
        );
        final size = tester.getSize(target.first);
        expect(size.width, greaterThanOrEqualTo(48));
        expect(size.height, greaterThanOrEqualTo(48));
      }
    });

    for (final w in [320.0, 360.0]) {
      for (final s in [1.0, 1.3, 2.0]) {
        testWidgets('does not overflow at ${w.toInt()} dp, ${s}x text', (
          tester,
        ) async {
          for (var i = 0; i < items.length; i++) {
            await pump(tester, i, width: w, scale: s);
            expect(tester.takeException(), isNull, reason: 'item $i selected');
          }
        });
      }
    }

    testWidgets('announces itself to a screen reader', (tester) async {
      final handle = tester.ensureSemantics();
      await pump(tester, 1);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Search')),
        isSemantics(label: 'Search', isButton: true, isSelected: true),
      );
      handle.dispose();
    });
  });

  group('state view (empty and offline)', () {
    Future<void> pump(
      WidgetTester tester,
      Widget view, {
      double scale = 1,
      double width = 360,
    }) async {
      setPhone(tester, width: width, textScale: scale);
      await tester.pumpWidget(_app(view));
    }

    testWidgets('shows icon tile, title, body and actions', (tester) async {
      var retried = 0;
      await pump(
        tester,
        TempoStateView(
          icon: Icons.cloud_off_rounded,
          title: "Can't reach your server",
          body: '192.168.1.20:8081 did not answer.',
          tint: TempoTokens.colors.warn,
          actions: [
            PillButton(
              label: 'Retry',
              icon: Icons.refresh_rounded,
              onPressed: () => retried++,
            ),
          ],
        ),
      );
      expect(find.text("Can't reach your server"), findsOneWidget);
      expect(find.text('192.168.1.20:8081 did not answer.'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      expect(retried, 1);
      expect(
        tester.getSize(find.byKey(const Key('state-icon-tile'))),
        Size.square(TempoTokens.size.stateIconTile),
      );
    });

    testWidgets('long copy wraps and stays inside 360 dp at 1.3x', (
      tester,
    ) async {
      await pump(
        tester,
        TempoStateView(
          icon: Icons.library_music_rounded,
          title: 'Your library is empty ${'really ' * 20}',
          body: Edge.longTitle * 2,
          actions: [PillButton(label: 'Scan library now', onPressed: () {})],
          footer: Edge.longArtist,
        ),
        scale: 1.3,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('scrolls rather than overflowing on a short, zoomed screen', (
      tester,
    ) async {
      setPhone(tester, width: 360, height: 360, textScale: 2);
      await tester.pumpWidget(
        _app(
          TempoStateView(
            icon: Icons.cloud_off_rounded,
            title: "Can't reach your server",
            body: 'The server did not answer. Check that it is running.',
            actions: [
              PillButton(label: 'Retry', onPressed: () {}),
              PillButton(
                label: 'Change server',
                primary: false,
                onPressed: () {},
              ),
            ],
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('buttons and headers', () {
    testWidgets('the primary pill is accent on on-accent', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          Center(
            child: PillButton(
              label: 'Play',
              icon: Icons.play_arrow_rounded,
              onPressed: () {},
            ),
          ),
          accent: const Color(0xFF3FD6D3),
        ),
      );
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(FilledButton),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color!.toARGB32(), 0xFF3FD6D3);
      expect(
        tester.getSize(find.byType(FilledButton)).height,
        TempoTokens.size.buttonHeight,
      );
    });

    testWidgets('the secondary pill is outlined and never accent-filled', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          Center(
            child: PillButton(
              label: 'Shuffle',
              primary: false,
              onPressed: () {},
            ),
          ),
        ),
      );
      expect(find.byType(OutlinedButton), findsOneWidget);
    });

    testWidgets('a disabled pill does not respond', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(const Center(child: PillButton(label: 'Wait', onPressed: null))),
      );
      await tester.tap(find.text('Wait'), warnIfMissed: false);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'the play button is a 56 dp accent circle with on-accent icon',
      (tester) async {
        setPhone(tester);
        var taps = 0;
        await tester.pumpWidget(
          _app(
            Center(child: PlayFab(onPressed: () => taps++)),
            accent: const Color(0xFFFFE600),
          ),
        );
        expect(
          tester.getSize(find.byType(PlayFab)),
          Size.square(TempoTokens.size.fab),
        );
        final icon = tester.widget<Icon>(find.byIcon(Icons.play_arrow_rounded));
        expect(icon.color!.toARGB32(), 0xFF0B0B0F);
        await tester.tap(find.byType(PlayFab));
        expect(taps, 1);
      },
    );

    testWidgets('a section header cuts a long title and keeps its action', (
      tester,
    ) async {
      setPhone(tester, textScale: 1.3);
      var tapped = 0;
      await tester.pumpWidget(
        _app(
          SectionHeader(
            title: Edge.longTitle,
            actionLabel: 'See all',
            onAction: () => tapped++,
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('See all'));
      expect(tapped, 1);
    });
  });

  group('PageHeader', () {
    testWidgets('shows a back button, the title and a subtitle', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(const PageHeader(title: 'Albums', subtitle: '40 albums')),
      );
      expect(find.text('Albums'), findsOneWidget);
      expect(find.text('40 albums'), findsOneWidget);
      expect(find.byTooltip('Back'), findsOneWidget);
      final t = tester.widget<Text>(find.text('Albums'));
      expect(t.style!.fontSize, 28);
      expect(t.style!.fontFamily, 'Space Grotesk');
    });

    testWidgets('the back button is at least 48 dp and pops the route', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTempoTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        const Scaffold(body: PageHeader(title: 'Inner')),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Inner'), findsOneWidget);
      final size = tester.getSize(find.byTooltip('Back'));
      expect(size.width, greaterThanOrEqualTo(TempoTokens.size.minTouch));
      expect(size.height, greaterThanOrEqualTo(TempoTokens.size.minTouch));
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Inner'), findsNothing);
    });

    testWidgets('no back button on a top level screen', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(const PageHeader(title: 'Playlists', showBack: false)),
      );
      expect(find.byTooltip('Back'), findsNothing);
    });

    testWidgets('actions sit at the end of the top row', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        _app(
          PageHeader(
            title: 'Albums',
            actions: [
              IconButton(onPressed: () {}, icon: const Icon(Icons.search)),
            ],
          ),
        ),
      );
      final action = tester.getTopRight(find.byIcon(Icons.search));
      expect(action.dx, greaterThan(300));
    });

    testWidgets('a very long title wraps to two lines then is cut', (
      tester,
    ) async {
      setPhone(tester, textScale: 1.3);
      await tester.pumpWidget(
        _app(PageHeader(title: Edge.longTitle, subtitle: Edge.longArtist)),
      );
      expect(tester.takeException(), isNull);
      final t = tester.widget<Text>(find.text(Edge.longTitle));
      expect(t.maxLines, 2);
      expect(t.overflow, TextOverflow.ellipsis);
    });

    for (final text in [Edge.arabic, Edge.hebrew, Edge.japanese, Edge.emoji]) {
      testWidgets('lays out "$text" at 1.3x', (tester) async {
        setPhone(tester, textScale: 1.3);
        await tester.pumpWidget(_app(PageHeader(title: text, subtitle: text)));
        expect(tester.takeException(), isNull);
      });
    }
  });
}
