import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/theme/appearance.dart';
import 'package:frontend/src/theme/appearance_providers.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/views/appearance.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/screen_harness.dart';

/// E4: Settings > Appearance. Accent source, Pure black, Motion. Every choice
/// applies at once and is kept for the next launch.
const _c = TempoTokens.colors;

Future<void> _open(
  WidgetTester tester, {
  AppearanceStorage? appearance,
  Color? wallpaper,
  FakeHandler? handler,
  double width = 360,
  double height = 800,
  double textScale = 1.0,
}) async {
  SharedPreferences.setMockInitialValues({});
  setPhone(tester, width: width, height: height, textScale: textScale);
  await tester.pumpWidget(
    host(
      const AppearancePage(),
      appearance: appearance,
      handler: handler,
      wallpaper: FakeWallpaper(wallpaper),
    ),
  );
  await settleScreen(tester);
}

Appearance _now(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AppearancePage)),
).read(appearanceProvider);

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(Key(key));
  await tester.ensureVisible(f);
  await tester.tap(f);
  await settleScreen(tester, rounds: 2);
  await tester.pump(const Duration(seconds: 1));
}

bool _selected(WidgetTester tester, String key) => find
    .descendant(
      of: find.byKey(Key(key)),
      matching: find.byIcon(Icons.radio_button_checked_rounded),
    )
    .evaluate()
    .isNotEmpty;

BuildContext _ctx(WidgetTester tester) =>
    tester.element(find.byType(AppearancePage));

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  group('layout', () {
    testWidgets('a back button, the title and three labelled groups', (
      tester,
    ) async {
      await _open(tester);
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(find.text('Appearance'), findsOneWidget);
      for (final label in ['ACCENT COLOUR', 'BACKGROUND', 'MOTION']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
    });

    testWidgets('three accent choices with what each does', (tester) async {
      await _open(tester);
      expect(find.text('Cover colour'), findsOneWidget);
      expect(find.text("Follows the song that's playing"), findsOneWidget);
      expect(find.text('Wallpaper colour'), findsOneWidget);
      expect(find.text('Tempo orange'), findsOneWidget);
      expect(find.text('Always #FF5A36'), findsOneWidget);
      expect(find.text('Pure black'), findsOneWidget);
      expect(find.text('Colour glides between songs'), findsOneWidget);
    });

    testWidgets('groups are 20 dp cards on the second surface', (tester) async {
      await _open(tester);
      for (final g in ['accent', 'background', 'motion']) {
        final deco =
            tester
                    .widget<DecoratedBox>(
                      find.byKey(Key('appearance-group-$g')),
                    )
                    .decoration
                as BoxDecoration;
        expect(deco.color, _c.surface2, reason: g);
        expect(deco.borderRadius, TempoTokens.radius.cardAll, reason: g);
      }
    });

    testWidgets('says Remove animations turns all motion off', (tester) async {
      await _open(tester);
      expect(
        find.text(
          "Android's Remove animations setting turns all motion here off.",
        ),
        findsOneWidget,
      );
    });

    testWidgets('rows are at least 64 dp and 48 dp targets', (tester) async {
      await _open(tester);
      for (final k in [
        'accent-cover',
        'accent-wallpaper',
        'accent-fixed',
        'appearance-pure-black',
        'appearance-motion',
      ]) {
        expect(
          tester.getSize(find.byKey(Key(k))).height,
          greaterThanOrEqualTo(64),
          reason: k,
        );
      }
    });

    testWidgets('the back button goes back', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const AppearancePage(),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(AppearancePage), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(AppearancePage), findsNothing);
    });
  });

  group('accent source', () {
    testWidgets('cover colour is chosen to begin with', (tester) async {
      await _open(tester);
      expect(_selected(tester, 'accent-cover'), isTrue);
      expect(_selected(tester, 'accent-wallpaper'), isFalse);
      expect(_selected(tester, 'accent-fixed'), isFalse);
    });

    testWidgets('choosing Tempo orange applies it and saves it', (
      tester,
    ) async {
      final storage = MemoryAppearanceStorage();
      final handler = FakeHandler()
        ..nowPlaying(track(1, accent: '#3FD6D3'), queue: [track(1)]);
      await _open(tester, appearance: storage, handler: handler);
      expect(_ctx(tester).accent.color.toARGB32(), 0xFF3FD6D3);
      await _tap(tester, 'accent-fixed');
      expect(_selected(tester, 'accent-fixed'), isTrue);
      expect(_now(tester).accentSource, AccentSource.fixed);
      expect(storage.read().accentSource, AccentSource.fixed);
      expect(_ctx(tester).accent.color.toARGB32(), 0xFFFF5A36);
    });

    testWidgets('wallpaper colour uses the wallpaper when the phone has one', (
      tester,
    ) async {
      final storage = MemoryAppearanceStorage();
      await _open(
        tester,
        appearance: storage,
        wallpaper: const Color(0xFF3FA0D6),
      );
      expect(find.text('Material You, Android 12 and later'), findsOneWidget);
      await _tap(tester, 'accent-wallpaper');
      expect(_now(tester).accentSource, AccentSource.wallpaper);
      expect(storage.read().accentSource, AccentSource.wallpaper);
      expect(_ctx(tester).accent.color.toARGB32(), 0xFF3FA0D6);
    });

    testWidgets('before Android 12 it says so and keeps the cover colour', (
      tester,
    ) async {
      final handler = FakeHandler()
        ..nowPlaying(track(1, accent: '#3FD6D3'), queue: [track(1)]);
      await _open(tester, handler: handler);
      expect(
        find.text('Not available on this phone, uses the cover colour'),
        findsOneWidget,
      );
      await _tap(tester, 'accent-wallpaper');
      expect(_ctx(tester).accent.color.toARGB32(), 0xFF3FD6D3);
    });

    testWidgets('each choice shows its colour as a dot', (tester) async {
      await _open(tester, wallpaper: const Color(0xFF3FA0D6));
      Color dot(String row) =>
          ((tester
                      .widget<DecoratedBox>(
                        find.descendant(
                          of: find.byKey(Key(row)),
                          matching: find.byKey(const Key('accent-dot')),
                        ),
                      )
                      .decoration)
                  as BoxDecoration)
              .color!;
      expect(dot('accent-fixed').toARGB32(), 0xFFFF5A36);
      expect(dot('accent-wallpaper').toARGB32(), 0xFF3FA0D6);
      // No song playing: the cover row shows the fallback.
      expect(dot('accent-cover').toARGB32(), 0xFFFF5A36);
    });
  });

  group('Pure black and Motion', () {
    testWidgets('both start off and on as the mockup has them', (tester) async {
      await _open(tester);
      Switch sw(String row) => tester.widget<Switch>(
        find.descendant(
          of: find.byKey(Key(row)),
          matching: find.byType(Switch),
        ),
      );
      expect(sw('appearance-pure-black').value, isFalse);
      expect(sw('appearance-motion').value, isTrue);
    });

    testWidgets('Pure black makes the background #000000 and is saved', (
      tester,
    ) async {
      final storage = MemoryAppearanceStorage();
      await _open(tester, appearance: storage);
      expect(Theme.of(_ctx(tester)).scaffoldBackgroundColor, _c.bg);
      await _tap(tester, 'appearance-pure-black');
      expect(_now(tester).pureBlack, isTrue);
      expect(storage.read().pureBlack, isTrue);
      expect(
        Theme.of(_ctx(tester)).scaffoldBackgroundColor.toARGB32(),
        0xFF000000,
      );
    });

    testWidgets('Motion off stops the glide and is saved', (tester) async {
      final storage = MemoryAppearanceStorage();
      await _open(tester, appearance: storage);
      expect(_ctx(tester).motionEnabled, isTrue);
      await _tap(tester, 'appearance-motion');
      expect(_now(tester).motion, isFalse);
      expect(storage.read().motion, isFalse);
      expect(_ctx(tester).motionEnabled, isFalse);
    });

    testWidgets('tapping anywhere on the row toggles it', (tester) async {
      await _open(tester);
      await tester.tap(
        find.text('Darker panels, saves a little battery on OLED'),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(_now(tester).pureBlack, isTrue);
    });

    testWidgets('a screen reader hears one switch with its title', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _open(tester);
      final node = tester.getSemantics(
        find.byKey(const Key('appearance-pure-black')),
      );
      expect(node.label, contains('Pure black'));
      expect(
        node.getSemanticsData().flagsCollection.isToggled,
        isNot(Tristate.none),
      );
      handle.dispose();
    });
  });

  group('kept between launches', () {
    testWidgets('the next launch starts with what was chosen', (tester) async {
      final storage = MemoryAppearanceStorage();
      await _open(tester, appearance: storage);
      await _tap(tester, 'accent-fixed');
      await _tap(tester, 'appearance-pure-black');
      await _tap(tester, 'appearance-motion');

      // A new launch: new widgets and providers, the same stored values.
      await tester.pumpWidget(const SizedBox.shrink());
      await _open(tester, appearance: storage);
      expect(_selected(tester, 'accent-fixed'), isTrue);
      expect(
        _now(tester),
        const Appearance(
          accentSource: AccentSource.fixed,
          pureBlack: true,
          motion: false,
        ),
      );
    });
  });

  group('small screens and big text', () {
    for (final scale in [1.0, 1.3]) {
      for (final w in [360.0, 320.0]) {
        testWidgets('${w.toInt()} dp at ${scale}x does not overflow', (
          tester,
        ) async {
          await _open(
            tester,
            width: w,
            height: 568,
            textScale: scale,
            wallpaper: const Color(0xFF3FA0D6),
          );
          expect(tester.takeException(), isNull);
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, -600),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        });
      }
    }
  });
}
