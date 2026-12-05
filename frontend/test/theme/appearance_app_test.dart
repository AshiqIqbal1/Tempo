import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/appearance.dart';
import 'package:tempo/src/theme/appearance_providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/screen_harness.dart';

/// Reports what a widget deep in the app sees of the theme.
class _Probe extends StatelessWidget {
  const _Probe(this.onBuild);
  final void Function(BuildContext context) onBuild;

  @override
  Widget build(BuildContext context) {
    onBuild(context);
    return const SizedBox.shrink();
  }
}

class _Seen {
  Color? accent;
  Color? bg;
  bool? motion;

  Widget get probe => _Probe((c) {
    accent = c.accent.color;
    bg = c.colors.bg;
    motion = c.motionEnabled;
  });
}

const _teal = '#3FD6D3';
const _purple = '#7B3FD6';

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  group('E4: Appearance is saved and comes back after a restart', () {
    test(
      'a setting written through the provider is read by the next launch',
      () async {
        SharedPreferences.setMockInitialValues({});
        final first = ProviderContainer(
          overrides: [
            appearanceStorageProvider.overrideWithValue(
              PrefsAppearanceStorage(await SharedPreferences.getInstance()),
            ),
          ],
        );
        addTearDown(first.dispose);
        expect(first.read(appearanceProvider), const Appearance());

        final n = first.read(appearanceProvider.notifier);
        await n.setAccentSource(AccentSource.fixed);
        await n.setPureBlack(true);
        await n.setMotion(false);
        expect(
          first.read(appearanceProvider),
          const Appearance(
            accentSource: AccentSource.fixed,
            pureBlack: true,
            motion: false,
          ),
        );

        // Next launch: a new container over the same stored values.
        final second = ProviderContainer(
          overrides: [
            appearanceStorageProvider.overrideWithValue(
              PrefsAppearanceStorage(await SharedPreferences.getInstance()),
            ),
          ],
        );
        addTearDown(second.dispose);
        expect(
          second.read(appearanceProvider),
          const Appearance(
            accentSource: AccentSource.fixed,
            pureBlack: true,
            motion: false,
          ),
        );
      },
    );

    test('changing one setting keeps the others', () async {
      final c = ProviderContainer(
        overrides: [
          appearanceStorageProvider.overrideWithValue(
            MemoryAppearanceStorage(
              const Appearance(pureBlack: true, motion: false),
            ),
          ),
        ],
      );
      addTearDown(c.dispose);
      await c
          .read(appearanceProvider.notifier)
          .setAccentSource(AccentSource.wallpaper);
      expect(
        c.read(appearanceProvider),
        const Appearance(
          accentSource: AccentSource.wallpaper,
          pureBlack: true,
          motion: false,
        ),
      );
    });
  });

  group('E4: Appearance is applied across the app', () {
    testWidgets('normal background by default', (tester) async {
      setPhone(tester);
      final seen = _Seen();
      await tester.pumpWidget(host(seen.probe));
      await tester.pump();
      expect(seen.bg!.toARGB32(), 0xFF0B0B0F);
      expect(seen.motion, isTrue);
    });

    testWidgets('Pure black makes the background #000000 everywhere', (
      tester,
    ) async {
      setPhone(tester);
      final seen = _Seen();
      await tester.pumpWidget(
        host(
          Scaffold(body: seen.probe),
          appearance: MemoryAppearanceStorage(
            const Appearance(pureBlack: true),
          ),
        ),
      );
      await tester.pump();
      expect(seen.bg!.toARGB32(), 0xFF000000);
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      // The scaffold takes its colour from the theme, not from a literal.
      expect(
        Theme.of(
          tester.element(find.byType(Scaffold)),
        ).scaffoldBackgroundColor.toARGB32(),
        0xFF000000,
      );
      expect(scaffold.backgroundColor, isNull);
    });

    testWidgets('flipping Pure black while the app runs repaints at once', (
      tester,
    ) async {
      setPhone(tester);
      final seen = _Seen();
      late WidgetRef ref;
      await tester.pumpWidget(
        host(
          Consumer(
            builder: (context, r, _) {
              ref = r;
              return seen.probe;
            },
          ),
        ),
      );
      await tester.pump();
      expect(seen.bg!.toARGB32(), 0xFF0B0B0F);
      await ref.read(appearanceProvider.notifier).setPureBlack(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(seen.bg!.toARGB32(), 0xFF000000);
    });

    testWidgets('the Motion switch reaches every widget', (tester) async {
      setPhone(tester);
      final seen = _Seen();
      await tester.pumpWidget(
        host(
          seen.probe,
          appearance: MemoryAppearanceStorage(const Appearance(motion: false)),
        ),
      );
      await tester.pump();
      expect(seen.motion, isFalse);
    });

    testWidgets('Remove animations in system settings also turns motion off', (
      tester,
    ) async {
      setPhone(tester);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final seen = _Seen();
      await tester.pumpWidget(host(seen.probe));
      await tester.pump();
      expect(seen.motion, isFalse);
    });

    group('accent source', () {
      Future<Color> accentWith(
        WidgetTester tester,
        AccentSource source, {
        Color? wallpaper,
        String? cover = _teal,
      }) async {
        setPhone(tester);
        final seen = _Seen();
        final handler = FakeHandler();
        if (cover != null) handler.nowPlaying(track(1, accent: cover));
        await tester.pumpWidget(
          host(
            seen.probe,
            handler: handler,
            appearance: MemoryAppearanceStorage(
              Appearance(accentSource: source),
            ),
            wallpaper: FakeWallpaper(wallpaper),
          ),
        );
        // Let the wallpaper colour arrive and the glide finish.
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        return seen.accent!;
      }

      testWidgets('from the cover', (tester) async {
        final c = await accentWith(tester, AccentSource.cover);
        expect(c.toARGB32(), 0xFF3FD6D3);
      });

      testWidgets('from the wallpaper', (tester) async {
        final c = await accentWith(
          tester,
          AccentSource.wallpaper,
          wallpaper: const Color(0xFFFFB627),
        );
        expect(c.toARGB32(), 0xFFFFB627);
      });

      testWidgets('wallpaper on a phone without Material You: the cover', (
        tester,
      ) async {
        final c = await accentWith(tester, AccentSource.wallpaper);
        expect(c.toARGB32(), 0xFF3FD6D3);
      });

      testWidgets('fixed #FF5A36 whatever is playing', (tester) async {
        final c = await accentWith(
          tester,
          AccentSource.fixed,
          wallpaper: const Color(0xFFFFB627),
        );
        expect(c.toARGB32(), 0xFFFF5A36);
      });

      testWidgets('nothing playing: the fallback for the cover source', (
        tester,
      ) async {
        final c = await accentWith(tester, AccentSource.cover, cover: null);
        expect(c.toARGB32(), 0xFFFF5A36);
      });

      testWidgets('a song with no accent field gives the fallback', (
        tester,
      ) async {
        setPhone(tester);
        final seen = _Seen();
        final handler = FakeHandler()..nowPlaying(track(1));
        await tester.pumpWidget(host(seen.probe, handler: handler));
        await tester.pump();
        expect(seen.accent!.toARGB32(), 0xFFFF5A36);
      });

      testWidgets('switching the source while a song plays re-tints the app', (
        tester,
      ) async {
        setPhone(tester);
        final seen = _Seen();
        late WidgetRef ref;
        final handler = FakeHandler()..nowPlaying(track(1, accent: _teal));
        await tester.pumpWidget(
          host(
            Consumer(
              builder: (context, r, _) {
                ref = r;
                return seen.probe;
              },
            ),
            handler: handler,
          ),
        );
        await tester.pump();
        expect(seen.accent!.toARGB32(), 0xFF3FD6D3);
        await ref
            .read(appearanceProvider.notifier)
            .setAccentSource(AccentSource.fixed);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(seen.accent!.toARGB32(), 0xFFFF5A36);
      });
    });
  });

  group('E2: the accent glides when the song changes', () {
    final from = resolveAccent(_teal).color;
    final to = resolveAccent(_purple).color;

    Future<_Seen> startOn(
      WidgetTester tester, {
      Appearance appearance = const Appearance(),
    }) async {
      setPhone(tester);
      final seen = _Seen();
      final handler = FakeHandler()..nowPlaying(track(1, accent: _teal));
      await tester.pumpWidget(
        host(
          seen.probe,
          handler: handler,
          appearance: MemoryAppearanceStorage(appearance),
        ),
      );
      await tester.pump();
      expect(seen.accent, from);
      // Next song. A bare pump() runs no frame unless one is already
      // scheduled, so the stream event is delivered with pump(Duration.zero).
      handler.nowPlaying(track(2, accent: _purple));
      await tester.pump(Duration.zero); // the event arrives, the scope rebuilds
      await tester.pump(Duration.zero); // the glide's first frame: no time yet
      return seen;
    }

    testWidgets('it moves through colours between the two, over about 0.4 s', (
      tester,
    ) async {
      final seen = await startOn(tester);
      final start = seen.accent!;
      expect(start, from);

      await tester.pump(TempoTokens.motion.accentGlide ~/ 2);
      final mid = seen.accent!;
      expect(mid, isNot(from));
      expect(mid, isNot(to));
      // Strictly between the two ends in every channel.
      for (final channel in <double Function(Color)>[
        (c) => c.r,
        (c) => c.g,
        (c) => c.b,
      ]) {
        final lo = channel(from) < channel(to) ? channel(from) : channel(to);
        final hi = channel(from) < channel(to) ? channel(to) : channel(from);
        expect(channel(mid), inInclusiveRange(lo, hi));
      }

      await tester.pump(TempoTokens.motion.accentGlide);
      expect(seen.accent, to);
    });

    testWidgets('it is still the old colour a moment before the glide ends', (
      tester,
    ) async {
      final seen = await startOn(tester);
      await tester.pump(
        TempoTokens.motion.accentGlide - const Duration(milliseconds: 40),
      );
      expect(seen.accent, isNot(to));
      await tester.pump(const Duration(milliseconds: 60));
      expect(seen.accent, to);
    });

    testWidgets('with the Motion switch off it changes at once', (
      tester,
    ) async {
      final seen = await startOn(
        tester,
        appearance: const Appearance(motion: false),
      );
      expect(seen.accent, to);
    });

    testWidgets('with Remove animations on it changes at once', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final seen = await startOn(tester);
      expect(seen.accent, to);
    });

    testWidgets('a song with the same accent does not restart the glide', (
      tester,
    ) async {
      setPhone(tester);
      final seen = _Seen();
      final handler = FakeHandler()..nowPlaying(track(1, accent: _teal));
      await tester.pumpWidget(host(seen.probe, handler: handler));
      await tester.pump();
      handler.nowPlaying(track(2, accent: _teal));
      await tester.pump(Duration.zero);
      expect(seen.accent, from);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('on-accent text never turns grey during the glide', (
      tester,
    ) async {
      setPhone(tester);
      Color? on;
      final handler = FakeHandler()..nowPlaying(track(1, accent: _teal));
      await tester.pumpWidget(
        host(_Probe((c) => on = c.accent.onColor), handler: handler),
      );
      await tester.pump();
      handler.nowPlaying(track(2, accent: _purple));
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);
      final allowed = {
        TempoTokens.colors.onAccentDark,
        TempoTokens.colors.white,
      };
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        expect(allowed, contains(on));
      }
      expect(on, resolveAccent(_purple).onColor);
    });
  });

  group('picked accent colour in the app', () {
    testWidgets('a picked colour tints the app whatever is playing', (
      tester,
    ) async {
      setPhone(tester);
      final seen = _Seen();
      final handler = FakeHandler()..nowPlaying(track(1, accent: _teal));
      await tester.pumpWidget(
        host(
          seen.probe,
          handler: handler,
          appearance: MemoryAppearanceStorage(
            const Appearance(
              accentSource: AccentSource.fixed,
              accentPreset: AccentPreset.rose,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(seen.accent, resolveAccent('#FF5C8A').color);
    });

    testWidgets('Deep blue reaches the app lightened', (tester) async {
      setPhone(tester);
      final seen = _Seen();
      await tester.pumpWidget(
        host(
          seen.probe,
          appearance: MemoryAppearanceStorage(
            const Appearance(
              accentSource: AccentSource.fixed,
              accentPreset: AccentPreset.deepBlue,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(seen.accent, resolveAccent('#2F5BEA').color);
      expect(seen.accent!.toARGB32(), isNot(0xFF2F5BEA));
    });

    test('picking a colour selects it and saves both choices', () async {
      SharedPreferences.setMockInitialValues({});
      final first = ProviderContainer(
        overrides: [
          appearanceStorageProvider.overrideWithValue(
            PrefsAppearanceStorage(await SharedPreferences.getInstance()),
          ),
        ],
      );
      addTearDown(first.dispose);
      await first
          .read(appearanceProvider.notifier)
          .pickAccentColour(AccentPreset.violet);
      const want = Appearance(
        accentSource: AccentSource.fixed,
        accentPreset: AccentPreset.violet,
      );
      expect(first.read(appearanceProvider), want);

      final second = ProviderContainer(
        overrides: [
          appearanceStorageProvider.overrideWithValue(
            PrefsAppearanceStorage(await SharedPreferences.getInstance()),
          ),
        ],
      );
      addTearDown(second.dispose);
      expect(second.read(appearanceProvider), want);
    });

    test('switching to the cover keeps the picked colour for later', () async {
      final c = ProviderContainer(
        overrides: [
          appearanceStorageProvider.overrideWithValue(
            MemoryAppearanceStorage(),
          ),
        ],
      );
      addTearDown(c.dispose);
      final n = c.read(appearanceProvider.notifier);
      await n.pickAccentColour(AccentPreset.gold);
      await n.setAccentSource(AccentSource.cover);
      expect(c.read(appearanceProvider).accentPreset, AccentPreset.gold);
      await n.setAccentSource(AccentSource.fixed);
      expect(c.read(appearanceProvider).accentPreset, AccentPreset.gold);
    });
  });
}
