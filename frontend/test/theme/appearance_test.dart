import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/appearance.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// E4: Settings > Appearance. The pure parts: what is stored, how it is read
/// back, which accent each source gives, and how the wallpaper colour is read.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('defaults', () {
    test('accent from the cover, normal background, motion on', () {
      const a = Appearance();
      expect(a.accentSource, AccentSource.cover);
      expect(a.pureBlack, isFalse);
      expect(a.motion, isTrue);
      expect(a.accentPreset, AccentPreset.tempoOrange);
    });

    test('copyWith changes one thing and equality follows the values', () {
      const a = Appearance();
      expect(a.copyWith(pureBlack: true).pureBlack, isTrue);
      expect(a.copyWith(pureBlack: true).motion, isTrue);
      expect(a.copyWith(), a);
      expect(a.copyWith(motion: false), isNot(a));
      expect(a.copyWith(motion: false).hashCode, isNot(a.hashCode));
    });
  });

  group('stored in shared preferences', () {
    test('nothing stored gives the defaults', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PrefsAppearanceStorage(
        await SharedPreferences.getInstance(),
      );
      expect(store.read(), const Appearance());
    });

    test('what is written is read back by a fresh instance', () async {
      SharedPreferences.setMockInitialValues({});
      const chosen = Appearance(
        accentSource: AccentSource.wallpaper,
        pureBlack: true,
        motion: false,
      );
      await PrefsAppearanceStorage(
        await SharedPreferences.getInstance(),
      ).write(chosen);

      // A new process: a new SharedPreferences over the same stored values.
      final reopened = PrefsAppearanceStorage(
        await SharedPreferences.getInstance(),
      );
      expect(reopened.read(), chosen);
    });

    test('every accent source survives a round trip', () async {
      for (final source in AccentSource.values) {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        await PrefsAppearanceStorage(
          prefs,
        ).write(Appearance(accentSource: source));
        expect(PrefsAppearanceStorage(prefs).read().accentSource, source);
      }
    });

    test(
      'unknown or wrongly typed stored values fall back per field',
      () async {
        SharedPreferences.setMockInitialValues({
          AppearanceKeys.accentSource: 'rainbow',
          AppearanceKeys.pureBlack: 'yes',
          AppearanceKeys.motion: 3,
        });
        final store = PrefsAppearanceStorage(
          await SharedPreferences.getInstance(),
        );
        expect(store.read(), const Appearance());
      },
    );

    test('one bad field does not reset the others', () async {
      SharedPreferences.setMockInitialValues({
        AppearanceKeys.accentSource: 'fixed',
        AppearanceKeys.pureBlack: true,
        AppearanceKeys.motion: 'nope',
      });
      final a = PrefsAppearanceStorage(
        await SharedPreferences.getInstance(),
      ).read();
      expect(a.accentSource, AccentSource.fixed);
      expect(a.pureBlack, isTrue);
      expect(a.motion, isTrue);
    });
  });

  group('which accent each source gives', () {
    const cover = '#3FD6D3';
    const fallback = 0xFFFF5A36;

    test('cover: the cover accent, resolved like everywhere else', () {
      final a = effectiveAccent(
        source: AccentSource.cover,
        coverHex: cover,
        wallpaper: const Color(0xFFFFB627),
      );
      expect(a.color.toARGB32(), 0xFF3FD6D3);
    });

    test('cover with no accent from the server: the fallback', () {
      expect(
        effectiveAccent(source: AccentSource.cover).color.toARGB32(),
        fallback,
      );
    });

    test('fixed: always #FF5A36 whatever the cover says', () {
      final a = effectiveAccent(
        source: AccentSource.fixed,
        coverHex: cover,
        wallpaper: const Color(0xFFFFB627),
      );
      expect(a.color.toARGB32(), fallback);
      expect(a.onColor, TempoTokens.colors.onAccentDark);
    });

    test('wallpaper: the wallpaper colour, not the cover', () {
      final a = effectiveAccent(
        source: AccentSource.wallpaper,
        coverHex: cover,
        wallpaper: const Color(0xFFFFB627),
      );
      expect(a.color.toARGB32(), 0xFFFFB627);
    });

    test('a dark wallpaper colour is lightened to 4.5:1 like a cover one', () {
      final a = effectiveAccent(
        source: AccentSource.wallpaper,
        wallpaper: const Color(0xFF1B2A6B),
      );
      expect(
        contrastRatio(a.color, TempoTokens.colors.bg),
        greaterThanOrEqualTo(kMinAccentContrast),
      );
      expect(a.color, isNot(const Color(0xFF1B2A6B)));
    });

    test('a grey wallpaper colour gives the fallback', () {
      final a = effectiveAccent(
        source: AccentSource.wallpaper,
        wallpaper: const Color(0xFF808080),
      );
      expect(a.color.toARGB32(), fallback);
    });

    test('no wallpaper colour (before Android 12): the cover accent', () {
      final a = effectiveAccent(
        source: AccentSource.wallpaper,
        coverHex: cover,
      );
      expect(a.color.toARGB32(), 0xFF3FD6D3);
    });

    test('no wallpaper colour and no cover accent: the fallback', () {
      expect(
        effectiveAccent(source: AccentSource.wallpaper).color.toARGB32(),
        fallback,
      );
    });

    test(
      'on-accent text always contrasts at least 4.5:1 or is the best of the two',
      () {
        for (final w in [
          const Color(0xFFFFE066),
          const Color(0xFF3FD6D3),
          const Color(0xFF8E2DE2),
        ]) {
          final a = effectiveAccent(
            source: AccentSource.wallpaper,
            wallpaper: w,
          );
          final best =
              [TempoTokens.colors.onAccentDark, TempoTokens.colors.white]
                  .map((c) => contrastRatio(a.color, c))
                  .reduce((x, y) => x > y ? x : y);
          expect(contrastRatio(a.color, a.onColor), best);
        }
      },
    );
  });

  group('wallpaper colour on Android 12 and later', () {
    const channel = MethodChannel('io.material.plugins/dynamic_color');

    void answerWith(Future<Object?> Function(MethodCall call) handler) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, handler);
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
    }

    test('Material You palette: the primary tone for a dark surface', () async {
      // The platform sends five tonal palettes of 13 tones (65 colours) as
      // an Int32List (a Kotlin IntArray: signed 32 bit values). Index 8 of
      // the first palette is tone 80, the primary colour for dark themes.
      const tone80 = 0xFFD0BCFF;
      final colours = [
        for (var i = 0; i < 65; i++)
          (i == 8 ? tone80 : 0xFF101010).toSigned(32),
      ];
      answerWith((call) async {
        expect(call.method, 'getCorePalette');
        return Int32List.fromList(colours);
      });
      final c = await const DynamicColorWallpaperSource().read();
      expect(c, isNotNull);
      expect(c!.toARGB32(), tone80);
    });

    test('before Android 12 the platform answers null: no colour', () async {
      answerWith((call) async => null);
      expect(await const DynamicColorWallpaperSource().read(), isNull);
    });

    test('a platform without the plugin: no colour, no crash', () async {
      // No handler registered: the optional channel completes with null.
      expect(await const DynamicColorWallpaperSource().read(), isNull);
    });

    test('a platform error: no colour, no crash', () async {
      answerWith((call) async => throw PlatformException(code: 'boom'));
      expect(await const DynamicColorWallpaperSource().read(), isNull);
    });
  });

  group('pure black', () {
    test('the pure black palette swaps only the surfaces', () {
      const normal = TempoTokens.colors;
      final black = TempoTokens.colorsPureBlack;
      expect(black.bg.toARGB32(), 0xFF000000);
      expect(black.text, normal.text);
      expect(black.fallbackAccent, normal.fallbackAccent);
      // Cards stay above the background so they still read as cards.
      expect(black.surface1, isNot(black.bg));
    });

    test('the theme follows the switch', () {
      expect(buildTempoTheme().scaffoldBackgroundColor.toARGB32(), 0xFF0B0B0F);
      final t = buildTempoTheme(pureBlack: true);
      expect(t.scaffoldBackgroundColor.toARGB32(), 0xFF000000);
      expect(
        t.extension<TempoPaletteTheme>()!.colors.bg.toARGB32(),
        0xFF000000,
      );
    });

    test('the accent still clears 4.5:1 on the black background', () {
      final a = resolveAccent('#1B2A6B');
      expect(
        contrastRatio(a.color, TempoTokens.colorsPureBlack.bg),
        greaterThanOrEqualTo(kMinAccentContrast),
      );
    });
  });

  group('E2: the accent glides between two songs', () {
    const a = TempoAccent(
      color: Color(0xFF3FD6D3),
      onColor: Color(0xFF0B0B0F),
      isFallback: false,
    );
    const b = TempoAccent(
      color: Color(0xFF7B3FD6),
      onColor: Color(0xFFFFFFFF),
      isFallback: false,
    );

    test('ends are exact', () {
      expect(TempoAccent.lerp(a, b, 0), a);
      expect(TempoAccent.lerp(a, b, 1), b);
    });

    test('the colour is between the two in the middle', () {
      final m = TempoAccent.lerp(a, b, 0.5).color;
      expect(m, Color.lerp(a.color, b.color, 0.5));
    });

    test('on-accent text steps at the halfway point, never goes grey', () {
      expect(TempoAccent.lerp(a, b, 0.49).onColor, a.onColor);
      expect(TempoAccent.lerp(a, b, 0.5).onColor, b.onColor);
    });

    test('the fallback flag follows the nearer end', () {
      const f = TempoAccent(
        color: Color(0xFFFF5A36),
        onColor: Color(0xFF0B0B0F),
        isFallback: true,
      );
      expect(TempoAccent.lerp(a, f, 0.2).isFallback, isFalse);
      expect(TempoAccent.lerp(a, f, 0.8).isFallback, isTrue);
    });

    test('the glide is about 0.4 s', () {
      expect(
        TempoTokens.motion.accentGlide.inMilliseconds,
        inInclusiveRange(350, 450),
      );
    });
  });

  group('accent colours you can pick', () {
    const raw = {
      AccentPreset.rose: 0xFFFF5C8A,
      AccentPreset.teal: 0xFF2EC4B6,
      AccentPreset.deepBlue: 0xFF2F5BEA,
      AccentPreset.violet: 0xFF9B7BFF,
      AccentPreset.emerald: 0xFF2FD08A,
      AccentPreset.gold: 0xFFF2B53A,
      AccentPreset.skyBlue: 0xFF4CC2FF,
      AccentPreset.magenta: 0xFFE35BEF,
      AccentPreset.lavender: 0xFFB9A6FF,
    };

    test('ten presets, Tempo orange first, with these names', () {
      expect(AccentPreset.values.first, AccentPreset.tempoOrange);
      expect(AccentPreset.values.map((p) => p.label).toList(), [
        'Tempo orange',
        'Rose',
        'Teal',
        'Deep blue',
        'Violet',
        'Emerald',
        'Gold',
        'Sky blue',
        'Magenta',
        'Lavender',
      ]);
    });

    test('each preset has the colour the owner picked', () {
      raw.forEach(
        (p, argb) => expect(p.color.toARGB32(), argb, reason: p.label),
      );
      expect(AccentPreset.tempoOrange.color.toARGB32(), 0xFFFF5A36);
    });

    test('fixed with Tempo orange is the fallback, as before', () {
      final a = effectiveAccent(
        source: AccentSource.fixed,
        preset: AccentPreset.tempoOrange,
      );
      expect(a.color.toARGB32(), 0xFFFF5A36);
      expect(a.isFallback, isTrue);
    });

    test('fixed resolves the picked colour through resolveAccent', () {
      for (final p in raw.keys) {
        final a = effectiveAccent(
          source: AccentSource.fixed,
          preset: p,
          coverHex: '#3FD6D3',
          wallpaper: const Color(0xFFFFB627),
        );
        expect(a, resolveAccent('#${raw[p]!.toRadixString(16).substring(2)}'));
        expect(a.isFallback, isFalse, reason: p.label);
      }
    });

    test('a preset is ignored when the source is cover or wallpaper', () {
      expect(
        effectiveAccent(
          source: AccentSource.cover,
          preset: AccentPreset.rose,
          coverHex: '#3FD6D3',
        ).color.toARGB32(),
        0xFF3FD6D3,
      );
      expect(
        effectiveAccent(
          source: AccentSource.wallpaper,
          preset: AccentPreset.rose,
          wallpaper: const Color(0xFFFFB627),
        ).color.toARGB32(),
        0xFFFFB627,
      );
    });

    test('Deep blue is lightened to read on the background', () {
      final a = effectiveAccent(
        source: AccentSource.fixed,
        preset: AccentPreset.deepBlue,
      );
      expect(a.color.toARGB32(), isNot(0xFF2F5BEA));
      expect(
        contrastRatio(a.color, TempoTokens.colors.bg),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('every preset reads on both backgrounds, and shows on a panel', () {
      for (final p in AccentPreset.values) {
        final a = effectiveAccent(source: AccentSource.fixed, preset: p);
        for (final bg in [
          TempoTokens.colors.bg,
          TempoTokens.colorsPureBlack.bg,
        ]) {
          expect(
            contrastRatio(a.color, bg),
            greaterThanOrEqualTo(4.5),
            reason: '${p.label} on ${bg.toARGB32().toRadixString(16)}',
          );
        }
        expect(
          contrastRatio(a.color, TempoTokens.colors.surface2),
          greaterThanOrEqualTo(3.0),
          reason: '${p.label} on a panel',
        );
        final best = [
          TempoTokens.colors.onAccentDark,
          TempoTokens.colors.white,
        ].map((c) => contrastRatio(a.color, c)).reduce((x, y) => x > y ? x : y);
        expect(contrastRatio(a.color, a.onColor), best, reason: p.label);
      }
    });

    test('the preset is kept under its own key and read back', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      for (final p in AccentPreset.values) {
        await PrefsAppearanceStorage(
          prefs,
        ).write(Appearance(accentSource: AccentSource.fixed, accentPreset: p));
        expect(prefs.getString(AppearanceKeys.accentColour), p.name);
        expect(
          PrefsAppearanceStorage(prefs).read().accentPreset,
          p,
          reason: p.label,
        );
      }
    });

    test('a missing or unknown stored colour is Tempo orange', () async {
      SharedPreferences.setMockInitialValues({
        AppearanceKeys.accentSource: 'fixed',
      });
      var store = PrefsAppearanceStorage(await SharedPreferences.getInstance());
      expect(store.read().accentPreset, AccentPreset.tempoOrange);
      expect(store.read().accentSource, AccentSource.fixed);

      for (final bad in <Object>['chartreuse', 7, true]) {
        SharedPreferences.setMockInitialValues({
          AppearanceKeys.accentSource: 'fixed',
          AppearanceKeys.pureBlack: true,
          AppearanceKeys.accentColour: bad,
        });
        store = PrefsAppearanceStorage(await SharedPreferences.getInstance());
        final a = store.read();
        expect(a.accentPreset, AccentPreset.tempoOrange, reason: '$bad');
        expect(a.accentSource, AccentSource.fixed);
        expect(a.pureBlack, isTrue);
      }
    });

    test('someone on Tempo orange today keeps it', () async {
      SharedPreferences.setMockInitialValues({
        AppearanceKeys.accentSource: 'fixed',
        AppearanceKeys.pureBlack: false,
        AppearanceKeys.motion: true,
      });
      final a = PrefsAppearanceStorage(
        await SharedPreferences.getInstance(),
      ).read();
      expect(
        effectiveAccent(source: a.accentSource, preset: a.accentPreset).color,
        TempoTokens.colors.fallbackAccent,
      );
    });

    test('copyWith and equality include the preset', () {
      const a = Appearance();
      expect(
        a.copyWith(accentPreset: AccentPreset.rose).accentPreset,
        AccentPreset.rose,
      );
      expect(a.copyWith(accentPreset: AccentPreset.rose), isNot(a));
      expect(
        a.copyWith(accentPreset: AccentPreset.rose).hashCode,
        isNot(a.hashCode),
      );
      expect(a.copyWith(), a);
    });
  });
}
