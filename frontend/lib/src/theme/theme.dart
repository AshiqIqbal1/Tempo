import 'package:flutter/material.dart';
import 'package:tempo/src/theme/accent.dart';
import 'package:tempo/src/theme/tokens.dart';

export 'package:tempo/src/theme/accent.dart';
export 'package:tempo/src/theme/layout.dart';
export 'package:tempo/src/theme/tokens.dart';

/// Shorthand for the token groups, so screens read `Tk.space.md`.
typedef Tk = TempoTokens;

/// The accent of the current screen, carried by the [ThemeData] so widgets
/// below can read it without plumbing.
class TempoAccentTheme extends ThemeExtension<TempoAccentTheme> {
  const TempoAccentTheme(this.accent);

  final TempoAccent accent;

  @override
  TempoAccentTheme copyWith({TempoAccent? accent}) =>
      TempoAccentTheme(accent ?? this.accent);

  @override
  TempoAccentTheme lerp(ThemeExtension<TempoAccentTheme>? other, double t) {
    if (other is! TempoAccentTheme) return this;
    final color = Color.lerp(accent.color, other.accent.color, t)!;
    return TempoAccentTheme(
      TempoAccent(
        color: color,
        onColor: onColorFor(color),
        isFallback: t < 0.5 ? accent.isFallback : other.accent.isFallback,
      ),
    );
  }
}

/// The palette in effect (default, or pure black), carried by the theme.
class TempoPaletteTheme extends ThemeExtension<TempoPaletteTheme> {
  const TempoPaletteTheme(this.colors);

  final TempoColors colors;

  @override
  TempoPaletteTheme copyWith({TempoColors? colors}) =>
      TempoPaletteTheme(colors ?? this.colors);

  @override
  TempoPaletteTheme lerp(ThemeExtension<TempoPaletteTheme>? other, double t) =>
      other is TempoPaletteTheme && t >= 0.5 ? other : this;
}

/// Whether the app may animate (the Appearance "Motion" switch).
class TempoMotionTheme extends ThemeExtension<TempoMotionTheme> {
  const TempoMotionTheme({required this.enabled});

  final bool enabled;

  @override
  TempoMotionTheme copyWith({bool? enabled}) =>
      TempoMotionTheme(enabled: enabled ?? this.enabled);

  @override
  TempoMotionTheme lerp(ThemeExtension<TempoMotionTheme>? other, double t) =>
      other is TempoMotionTheme && t >= 0.5 ? other : this;
}

extension TempoThemeContext on BuildContext {
  /// False when the user turned Motion off in Appearance, or Android's
  /// Remove animations setting is on.
  bool get motionEnabled =>
      (Theme.of(this).extension<TempoMotionTheme>()?.enabled ?? true) &&
      !MediaQuery.disableAnimationsOf(this);

  /// [duration] when motion is on, zero otherwise.
  Duration motion(Duration duration) =>
      motionEnabled ? duration : Duration.zero;

  /// The surface and text colours in effect here.
  TempoColors get colors =>
      Theme.of(this).extension<TempoPaletteTheme>()?.colors ??
      TempoTokens.colors;

  /// The accent in effect here (the fallback outside any accent scope).
  TempoAccent get accent =>
      Theme.of(this).extension<TempoAccentTheme>()?.accent ??
      resolveAccent(null);
}

/// Builds the app theme from the direction B tokens.
///
/// [accent] is an already resolved accent colour; [accentHex] is the raw
/// `#RRGGBB` from the server, resolved (and contrast-checked) here. With
/// neither, the accent is the fallback.
ThemeData buildTempoTheme({
  Color? accent,
  String? accentHex,
  bool pureBlack = false,
  bool motion = true,
}) {
  final base = _baseTheme(
    pureBlack ? TempoTokens.colorsPureBlack : TempoTokens.colors,
    motion,
  );
  final resolved = accent != null
      ? TempoAccent(
          color: accent,
          onColor: onColorFor(accent),
          isFallback: accent == TempoTokens.colors.fallbackAccent,
        )
      : resolveAccent(accentHex);
  return themeWithAccent(base, resolved);
}

/// [base] re-tinted with [accent]: the colour scheme, the Material widgets
/// that follow the primary colour, and the [TempoAccentTheme] extension.
ThemeData themeWithAccent(ThemeData base, TempoAccent accent) {
  final c = base.extension<TempoPaletteTheme>()?.colors ?? TempoTokens.colors;
  final cs = base.colorScheme.copyWith(
    primary: accent.color,
    onPrimary: accent.onColor,
    secondary: accent.color,
    onSecondary: accent.onColor,
    primaryContainer: Color.alphaBlend(
      accent.color.withValues(alpha: _containerMix),
      c.surface1,
    ),
    onPrimaryContainer: c.text,
  );
  return base.copyWith(
    colorScheme: cs,
    extensions: [
      TempoAccentTheme(accent),
      ...base.extensions.values.where((e) => e is! TempoAccentTheme),
    ],
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: accent.color,
      linearTrackColor: c.surface3,
      circularTrackColor: Colors.transparent,
    ),
    sliderTheme: base.sliderTheme.copyWith(
      activeTrackColor: accent.color,
      thumbColor: c.white,
      overlayColor: accent.color.withValues(alpha: _overlayAlpha),
    ),
    switchTheme: SwitchThemeData(
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? accent.color : c.surface3,
      ),
      thumbColor: WidgetStateProperty.resolveWith(
        (s) =>
            s.contains(WidgetState.selected) ? accent.onColor : c.textSecondary,
      ),
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: _pillButton(
        background: accent.color,
        foreground: accent.onColor,
        c: c,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: accent.color,
        textStyle: TempoTokens.type.button,
        minimumSize: Size(0, TempoTokens.size.minTouch),
        shape: const StadiumBorder(),
      ),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: accent.color,
      selectionColor: accent.color.withValues(alpha: _selectionAlpha),
      selectionHandleColor: accent.color,
    ),
  );
}

const double _containerMix = 0.20;
const double _overlayAlpha = 0.16;
const double _selectionAlpha = 0.35;
const double _trackInactiveAlpha = 0.22;
const double _splashAlpha = 0.06;

ButtonStyle _pillButton({
  required Color background,
  required Color foreground,
  required TempoColors c,
}) {
  const z = TempoTokens.size;
  return FilledButton.styleFrom(
    backgroundColor: background,
    foregroundColor: foreground,
    disabledBackgroundColor: c.surface3,
    disabledForegroundColor: c.textTertiary,
    minimumSize: Size(0, z.buttonHeight),
    padding: EdgeInsets.symmetric(horizontal: TempoTokens.space.lg),
    shape: const StadiumBorder(),
    textStyle: TempoTokens.type.button,
  );
}

ThemeData _baseTheme(TempoColors c, bool motion) {
  const t = TempoTokens.type;
  const r = TempoTokens.radius;
  const z = TempoTokens.size;
  const sp = TempoTokens.space;

  final scheme = ColorScheme.dark(
    primary: c.fallbackAccent,
    onPrimary: c.onAccentDark,
    secondary: c.fallbackAccent,
    onSecondary: c.onAccentDark,
    surface: c.bg,
    onSurface: c.text,
    onSurfaceVariant: c.textSecondary,
    surfaceContainerLowest: c.bg,
    surfaceContainerLow: c.surface1,
    surfaceContainer: c.surface1,
    surfaceContainerHigh: c.surface2,
    surfaceContainerHighest: c.surface3,
    surfaceTint: Colors.transparent,
    error: c.danger,
    onError: c.onAccentDark,
    outline: c.outline,
    outlineVariant: c.hairline,
    inverseSurface: c.inverseSurface,
    onInverseSurface: c.onInverseSurface,
    scrim: c.scrim,
  );

  final text = _textTheme(c);

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    extensions: [
      TempoPaletteTheme(c),
      TempoMotionTheme(enabled: motion),
    ],
    scaffoldBackgroundColor: c.bg,
    canvasColor: c.bg,
    textTheme: text,
    primaryTextTheme: text,
    iconTheme: IconThemeData(color: c.text, size: z.icon),
    dividerTheme: DividerThemeData(color: c.hairline, space: 1, thickness: 1),
    splashColor: c.white.withValues(alpha: _splashAlpha),
    highlightColor: c.white.withValues(alpha: _splashAlpha / 2),
    appBarTheme: AppBarTheme(
      backgroundColor: c.bg,
      foregroundColor: c.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      toolbarHeight: z.appBarHeight,
      titleTextStyle: text.titleMedium,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface2,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: c.surface2,
      shape: RoundedRectangleBorder(borderRadius: r.sheetTop),
      showDragHandle: false,
      clipBehavior: Clip.antiAlias,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface2,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: r.heroAll),
      titleTextStyle: text.headlineSmall,
      contentTextStyle: text.bodyMedium!.copyWith(color: c.textSecondary),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.inverseSurface,
      contentTextStyle: t.body.copyWith(color: c.onInverseSurface),
      actionTextColor: c.onInverseSurface,
      shape: RoundedRectangleBorder(borderRadius: r.cardAll),
      behavior: SnackBarBehavior.floating,
      insetPadding: EdgeInsets.all(sp.sm),
    ),
    listTileTheme: ListTileThemeData(
      textColor: c.text,
      iconColor: c.textSecondary,
      titleTextStyle: text.titleMedium,
      subtitleTextStyle: text.bodySmall,
      contentPadding: EdgeInsets.symmetric(horizontal: z.gutter),
      minVerticalPadding: sp.xs,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.surface2,
      hintStyle: t.body.copyWith(color: c.textTertiary),
      contentPadding: EdgeInsets.symmetric(horizontal: sp.md),
      border: OutlineInputBorder(
        borderRadius: r.thumbAll,
        borderSide: BorderSide.none,
      ),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: z.seekTrack,
      inactiveTrackColor: c.white.withValues(alpha: _trackInactiveAlpha),
      thumbShape: RoundSliderThumbShape(
        enabledThumbRadius: z.seekThumb / 2,
        elevation: 2,
      ),
      overlayShape: RoundSliderOverlayShape(overlayRadius: z.seekThumb),
      trackShape: const RoundedRectSliderTrackShape(),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.surface2,
      selectedColor: c.text,
      labelStyle: t.chip.copyWith(color: c.textSecondary),
      secondaryLabelStyle: t.chip.copyWith(color: c.bg),
      shape: const StadiumBorder(),
      side: BorderSide.none,
      padding: EdgeInsets.symmetric(horizontal: sp.xs),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: c.text,
        side: BorderSide(color: c.outline),
        minimumSize: Size(0, z.buttonHeight),
        padding: EdgeInsets.symmetric(horizontal: sp.lg),
        shape: const StadiumBorder(),
        textStyle: t.button,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: c.text,
        minimumSize: Size.square(z.minTouch),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.surface2,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: r.thumbAll),
      textStyle: t.body.copyWith(color: c.text),
    ),
  );
}

TextTheme _textTheme(TempoColors c) {
  const t = TempoTokens.type;
  TextStyle on(TextStyle s, Color color) => s.copyWith(color: color);
  return TextTheme(
    displayLarge: on(t.displayLarge, c.text),
    displayMedium: on(t.titleLarge, c.text),
    displaySmall: on(t.titleMedium, c.text),
    headlineLarge: on(t.titleLarge, c.text),
    headlineMedium: on(t.titleMedium, c.text),
    headlineSmall: on(t.titleMedium, c.text),
    titleLarge: on(t.titleLarge, c.text),
    titleMedium: on(t.titleSmall, c.text),
    titleSmall: on(t.chip, c.text),
    bodyLarge: on(t.body, c.text),
    bodyMedium: on(t.body, c.text),
    bodySmall: on(t.bodySmall, c.textSecondary),
    labelLarge: on(t.button, c.text),
    labelMedium: on(t.chip, c.textSecondary),
    labelSmall: on(t.caption, c.textSecondary),
  );
}
