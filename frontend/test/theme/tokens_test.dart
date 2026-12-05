import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/tempo_style.dart';

/// The direction B values on the Tempo UI board (board.css `.dB` and
/// board.js `DIRS.B`). If the board changes, this table changes with it.
void main() {
  const c = TempoTokens.colors;

  group('colour tokens match direction B', () {
    test('surfaces are the Dark grey page colour, not black', () {
      expect(c.bg.toARGB32(), 0xFF121216);
      expect(c.surface1.toARGB32(), 0xFF1C1C22);
      expect(c.surface2.toARGB32(), 0xFF26262E);
      expect(c.surface3.toARGB32(), 0xFF32323C);
      expect(c.navSurface.toARGB32(), 0xFF22222A);
      expect(c.miniBase.toARGB32(), 0xFF1A1A20);
    });

    test('the connect and sign-in screens use the same Dark grey', () {
      expect(TempoStyle.background.toARGB32(), c.bg.toARGB32());
      // The dimmest text there still reads on it (3:1 for secondary text).
      final faint = Color.alphaBlend(TempoStyle.faint, TempoStyle.background);
      final l1 = relativeLuminance(faint) + 0.05;
      final l2 = relativeLuminance(TempoStyle.background) + 0.05;
      expect(l1 / l2, greaterThanOrEqualTo(3));
    });

    test(
      'each surface steps up from the page, so cards still read as cards',
      () {
        final steps = [c.bg, c.surface1, c.surface2, c.surface3];
        for (var i = 1; i < steps.length; i++) {
          expect(
            relativeLuminance(steps[i]),
            greaterThan(relativeLuminance(steps[i - 1])),
            reason: 'surface $i is lighter than the one before',
          );
        }
        expect(
          relativeLuminance(c.navSurface),
          greaterThan(relativeLuminance(c.bg)),
        );
        expect(
          relativeLuminance(c.miniBase),
          greaterThan(relativeLuminance(c.bg)),
        );
      },
    );

    test('contrast on the grey: text, secondary text and the accent read', () {
      final surfaces = {
        'bg': c.bg,
        'surface1': c.surface1,
        'surface2': c.surface2,
        'nav': c.navSurface,
        'mini': c.miniBase,
      };
      for (final entry in surfaces.entries) {
        expect(
          contrastRatio(c.text, entry.value),
          greaterThanOrEqualTo(7),
          reason: 'text on ${entry.key}',
        );
        expect(
          contrastRatio(c.textSecondary, entry.value),
          greaterThanOrEqualTo(4.5),
          reason: 'secondary text on ${entry.key}',
        );
        expect(
          contrastRatio(c.fallbackAccent, entry.value),
          greaterThanOrEqualTo(4.5),
          reason: 'the accent on ${entry.key}',
        );
      }
      expect(
        contrastRatio(c.textSecondary, c.surface3),
        greaterThanOrEqualTo(4.5),
        reason: 'secondary text on the lightest surface',
      );
      // Hints and numerals only: kept at 3:1 on the page, as before.
      expect(
        contrastRatio(c.textTertiary, c.bg),
        greaterThanOrEqualTo(3),
        reason: 'tertiary text on the page',
      );
    });

    test('the mini player tint keeps white text readable', () {
      for (final accent in [c.fallbackAccent, const Color(0xFFF2B53A)]) {
        final tint = Color.alphaBlend(
          accent.withValues(alpha: TempoTokens.wash.tintMini),
          c.miniBase,
        );
        expect(contrastRatio(c.white, tint), greaterThanOrEqualTo(4.5));
      }
    });

    test('Pure black stays an option and still swaps only the surfaces', () {
      final black = TempoTokens.colorsPureBlack;
      expect(black.bg.toARGB32(), 0xFF000000);
      expect(black.surface1.toARGB32(), 0xFF0C0C10);
      expect(black.text, c.text);
    });

    test('text', () {
      expect(c.text.toARGB32(), 0xFFF5F5F7);
      expect(c.textSecondary.toARGB32(), 0xFFA1A1AA);
      expect(c.textTertiary.toARGB32(), 0xFF62626C);
    });

    test('accent fallback, on-accent text and status colours', () {
      expect(c.fallbackAccent.toARGB32(), 0xFFFF5A36);
      expect(c.onAccentDark.toARGB32(), 0xFF0B0B0F);
      expect(c.white.toARGB32(), 0xFFFFFFFF);
      expect(c.danger.toARGB32(), 0xFFFF5C5C);
      expect(c.warn.toARGB32(), 0xFFFFB547);
    });

    test('hairline is white at 7 percent', () {
      expect(c.hairline.toARGB32() & 0xFFFFFF, 0xFFFFFF);
      expect(c.hairline.a, closeTo(0.07, 0.005));
    });
  });

  group('type scale matches direction B', () {
    const t = TempoTokens.type;

    void expectStyle(
      TextStyle s, {
      required double size,
      required double line,
      required FontWeight weight,
      required String family,
      double? spacingEm,
    }) {
      expect(s.fontSize, size);
      expect(s.height! * s.fontSize!, closeTo(line, 1e-9));
      expect(s.fontWeight, weight);
      expect(s.fontFamily, family);
      if (spacingEm != null) {
        expect(s.letterSpacing! / s.fontSize!, closeTo(spacingEm, 1e-9));
      }
    }

    test('display 40/44 700 -2.5% in Space Grotesk', () {
      expectStyle(
        t.displayLarge,
        size: 40,
        line: 44,
        weight: FontWeight.w700,
        family: 'Space Grotesk',
        spacingEm: -0.025,
      );
    });

    test('title large 28/32 700, medium 20/26 600 in Space Grotesk', () {
      expectStyle(
        t.titleLarge,
        size: 28,
        line: 32,
        weight: FontWeight.w700,
        family: 'Space Grotesk',
        spacingEm: -0.015,
      );
      expectStyle(
        t.titleMedium,
        size: 20,
        line: 26,
        weight: FontWeight.w600,
        family: 'Space Grotesk',
        spacingEm: -0.01,
      );
    });

    test(
      'title small 16/22 600, body 15/22 400, body small 13/18 in Inter',
      () {
        expectStyle(
          t.titleSmall,
          size: 16,
          line: 22,
          weight: FontWeight.w600,
          family: 'Inter',
        );
        expectStyle(
          t.body,
          size: 15,
          line: 22,
          weight: FontWeight.w400,
          family: 'Inter',
        );
        expectStyle(
          t.bodySmall,
          size: 13,
          line: 18,
          weight: FontWeight.w400,
          family: 'Inter',
        );
      },
    );

    test('label 12/16 600 caps with tracking, caption 11/14 500', () {
      expectStyle(
        t.label,
        size: 12,
        line: 16,
        weight: FontWeight.w600,
        family: 'Inter',
        spacingEm: 0.08,
      );
      expectStyle(
        t.caption,
        size: 11,
        line: 14,
        weight: FontWeight.w500,
        family: 'Inter',
      );
    });

    test('every style carries a matching wght variation', () {
      for (final s in t.all) {
        final v = s.fontVariations!.singleWhere((v) => v.axis == 'wght');
        expect(
          v.value,
          s.fontWeight!.value.toDouble(),
          reason: '${s.fontSize}',
        );
      }
    });

    test('the two bundled families are the only ones used', () {
      expect({for (final s in t.all) s.fontFamily}, {'Space Grotesk', 'Inter'});
    });

    test('no style carries a colour, so the theme decides it', () {
      for (final s in t.all) {
        expect(s.color, isNull);
      }
    });
  });

  group('spacing, radius and sizes', () {
    test('spacing sits on the 8 pt grid with 4 pt half steps', () {
      const s = TempoTokens.space;
      expect([s.xs, s.md, s.lg, s.xl, s.xxl], [8, 16, 24, 32, 48]);
      for (final v in s.all) {
        expect(v % 4, 0, reason: '$v is off the 4 pt half grid');
      }
      expect(TempoTokens.size.gutter, 16);
    });

    test('radius is 14 / 20 / 28 plus a pill', () {
      const r = TempoTokens.radius;
      expect([r.thumb, r.card, r.hero], [14, 20, 28]);
      expect(r.pill, greaterThanOrEqualTo(999));
    });

    test('every size token is positive and an integer dp value', () {
      for (final v in TempoTokens.size.all) {
        expect(v, greaterThan(0));
        expect(v, v.roundToDouble());
      }
    });

    test('rows, buttons and the nav bar match the mockup dimensions', () {
      const z = TempoTokens.size;
      expect(z.rowHeight, 68);
      expect(z.rowCover, 52);
      expect(z.navHeight, 64);
      expect(z.fab, 56);
      expect(z.playButton, 84);
      expect(z.fieldHeight, 56);
      expect(z.chipHeight, 36);
      expect(z.buttonHeight, 48);
    });

    test('touch targets are at least 48 dp', () {
      const z = TempoTokens.size;
      expect(z.minTouch, greaterThanOrEqualTo(48));
    });
  });

  group('one ThemeData from the tokens', () {
    final theme = buildTempoTheme();

    test('is dark with the Dark grey background on every screen', () {
      expect(theme.brightness, Brightness.dark);
      expect(theme.scaffoldBackgroundColor, c.bg);
      expect(theme.scaffoldBackgroundColor.toARGB32(), 0xFF121216);
      expect(theme.colorScheme.surface, c.bg);
      expect(theme.canvasColor.toARGB32(), 0xFF121216);
      expect(theme.appBarTheme.backgroundColor!.toARGB32(), 0xFF121216);
    });

    test('text theme uses the token styles', () {
      final tt = theme.textTheme;
      expect(tt.displayLarge!.fontFamily, 'Space Grotesk');
      expect(tt.displayLarge!.fontSize, 40);
      expect(tt.titleLarge!.fontSize, 28);
      expect(tt.titleMedium!.fontFamily, 'Inter');
      expect(tt.bodyMedium!.fontSize, 15);
      expect(tt.bodySmall!.fontSize, 13);
      expect(tt.labelSmall!.fontSize, 11);
    });

    test('text colours come from the token palette', () {
      expect(theme.textTheme.bodyMedium!.color, c.text);
      expect(theme.textTheme.bodySmall!.color, c.textSecondary);
    });

    test('the default accent is the fallback', () {
      expect(theme.colorScheme.primary, c.fallbackAccent);
      expect(theme.colorScheme.onPrimary, c.onAccentDark);
    });

    test('an accent re-tints the Material colour scheme', () {
      final t = buildTempoTheme(accent: const Color(0xFF3FD6D3));
      expect(t.colorScheme.primary.toARGB32(), 0xFF3FD6D3);
      expect(t.colorScheme.onPrimary.toARGB32(), 0xFF0B0B0F);
      expect(
        t.extension<TempoAccentTheme>()!.accent.color.toARGB32(),
        0xFF3FD6D3,
      );
    });

    test('an unusable accent falls back through the same path', () {
      final t = buildTempoTheme(accentHex: 'not a colour');
      expect(t.colorScheme.primary, c.fallbackAccent);
      expect(t.extension<TempoAccentTheme>()!.accent.isFallback, isTrue);
    });

    test('sheets, dialogs and snack bars use the token radii', () {
      expect(
        theme.bottomSheetTheme.shape,
        isA<RoundedRectangleBorder>().having(
          (s) => s.borderRadius,
          'radius',
          BorderRadius.vertical(top: Radius.circular(28)),
        ),
      );
      expect(
        theme.dialogTheme.shape,
        isA<RoundedRectangleBorder>().having(
          (s) => s.borderRadius,
          'radius',
          BorderRadius.circular(28),
        ),
      );
      expect(
        theme.snackBarTheme.shape,
        isA<RoundedRectangleBorder>().having(
          (s) => s.borderRadius,
          'radius',
          BorderRadius.circular(20),
        ),
      );
    });

    test('does not fetch fonts: the theme works with no network', () {
      // google_fonts is gone; text styles name bundled families only.
      expect(theme.textTheme.bodyMedium!.fontFamily, 'Inter');
    });

    test('Material components pick up the accent', () {
      final t = buildTempoTheme(accent: const Color(0xFF3FD6D3));
      expect(t.sliderTheme.activeTrackColor!.toARGB32(), 0xFF3FD6D3);
      expect(t.progressIndicatorTheme.color!.toARGB32(), 0xFF3FD6D3);
      expect(
        t.switchTheme.trackColor!.resolve({WidgetState.selected})!.toARGB32(),
        0xFF3FD6D3,
      );
    });
  });
}
