import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:tempo/src/theme/accent.dart';
import 'package:tempo/src/theme/tokens.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where the accent colour comes from (Settings > Appearance).
enum AccentSource {
  /// The cover of the song that is playing.
  cover,

  /// The phone's wallpaper (Material You), on Android 12 and later. On an
  /// older phone this is the cover colour.
  wallpaper,

  /// A colour you pick from the [AccentPreset] list, whatever is playing.
  fixed,
}

/// The colours you can pick for [AccentSource.fixed]. Tempo orange is the
/// fallback accent and the default.
enum AccentPreset {
  tempoOrange('Tempo orange', null),
  rose('Rose', '#FF5C8A'),
  teal('Teal', '#2EC4B6'),
  deepBlue('Deep blue', '#2F5BEA'),
  violet('Violet', '#9B7BFF'),
  emerald('Emerald', '#2FD08A'),
  gold('Gold', '#F2B53A'),
  skyBlue('Sky blue', '#4CC2FF'),
  magenta('Magenta', '#E35BEF'),
  lavender('Lavender', '#B9A6FF');

  const AccentPreset(this.label, this.hex);

  /// What it is called on screen.
  final String label;

  /// The colour as `#RRGGBB`, or null for Tempo orange, which is the
  /// fallback accent.
  final String? hex;

  /// The colour as picked, before it is lightened to read on the background.
  Color get color => parseHexColor(hex) ?? TempoTokens.colors.fallbackAccent;
}

/// The three Appearance choices.
@immutable
class Appearance {
  const Appearance({
    this.accentSource = AccentSource.cover,
    this.accentPreset = AccentPreset.tempoOrange,
    this.pureBlack = false,
    this.motion = true,
  });

  final AccentSource accentSource;

  /// The colour used when [accentSource] is [AccentSource.fixed]. It is kept
  /// while another source is chosen, so coming back finds it again.
  final AccentPreset accentPreset;

  /// A #000000 background for OLED screens.
  final bool pureBlack;

  /// Animations on. Off turns off the accent glide and the cover fade-in.
  /// Android's own Remove animations setting is honoured on top of this.
  final bool motion;

  Appearance copyWith({
    AccentSource? accentSource,
    AccentPreset? accentPreset,
    bool? pureBlack,
    bool? motion,
  }) => Appearance(
    accentSource: accentSource ?? this.accentSource,
    accentPreset: accentPreset ?? this.accentPreset,
    pureBlack: pureBlack ?? this.pureBlack,
    motion: motion ?? this.motion,
  );

  @override
  bool operator ==(Object other) =>
      other is Appearance &&
      other.accentSource == accentSource &&
      other.accentPreset == accentPreset &&
      other.pureBlack == pureBlack &&
      other.motion == motion;

  @override
  int get hashCode =>
      Object.hash(accentSource, accentPreset, pureBlack, motion);

  @override
  String toString() =>
      'Appearance(${accentSource.name}, ${accentPreset.name}, pureBlack: $pureBlack, '
      'motion: $motion)';
}

/// Shared preferences keys for [Appearance].
abstract final class AppearanceKeys {
  static const accentSource = 'appearance.accent_source';
  static const accentColour = 'appearance.accent_colour';
  static const pureBlack = 'appearance.pure_black';
  static const motion = 'appearance.motion';
}

/// Where [Appearance] is kept between launches.
abstract class AppearanceStorage {
  Appearance read();
  Future<void> write(Appearance appearance);
}

/// Shared preferences. A missing, unknown or wrongly typed value falls back
/// to the default for that one field, so a bad value never resets the rest.
class PrefsAppearanceStorage implements AppearanceStorage {
  PrefsAppearanceStorage(this._prefs);

  final SharedPreferences _prefs;

  @override
  Appearance read() {
    const d = Appearance();
    final source = _prefs.get(AppearanceKeys.accentSource);
    final colour = _prefs.get(AppearanceKeys.accentColour);
    final black = _prefs.get(AppearanceKeys.pureBlack);
    final motion = _prefs.get(AppearanceKeys.motion);
    return Appearance(
      accentSource: AccentSource.values.firstWhere(
        (s) => s.name == source,
        orElse: () => d.accentSource,
      ),
      accentPreset: AccentPreset.values.firstWhere(
        (p) => p.name == colour,
        orElse: () => d.accentPreset,
      ),
      pureBlack: black is bool ? black : d.pureBlack,
      motion: motion is bool ? motion : d.motion,
    );
  }

  @override
  Future<void> write(Appearance a) async {
    await Future.wait([
      _prefs.setString(AppearanceKeys.accentSource, a.accentSource.name),
      _prefs.setString(AppearanceKeys.accentColour, a.accentPreset.name),
      _prefs.setBool(AppearanceKeys.pureBlack, a.pureBlack),
      _prefs.setBool(AppearanceKeys.motion, a.motion),
    ]);
  }
}

/// Keeps nothing between launches. The default when no storage is provided,
/// and what tests use.
class MemoryAppearanceStorage implements AppearanceStorage {
  MemoryAppearanceStorage([this._value = const Appearance()]);

  Appearance _value;

  @override
  Appearance read() => _value;

  @override
  Future<void> write(Appearance appearance) async => _value = appearance;
}

/// The accent to draw with.
///
/// [coverHex] is the playing song's `accent` field. [preset] is the colour
/// picked for [AccentSource.fixed]. [wallpaper] is the
/// phone's wallpaper colour, or null when it is not available (before
/// Android 12), in which case the wallpaper choice shows the cover colour.
/// Every source goes through [resolveAccent], so contrast and the fallback
/// rules are the same whichever one is chosen.
TempoAccent effectiveAccent({
  required AccentSource source,
  AccentPreset preset = AccentPreset.tempoOrange,
  String? coverHex,
  Color? wallpaper,
}) => switch (source) {
  AccentSource.cover => resolveAccent(coverHex),
  AccentSource.fixed => resolveAccent(preset.hex),
  AccentSource.wallpaper =>
    wallpaper != null ? resolveAccentColor(wallpaper) : resolveAccent(coverHex),
};

/// Reads the phone's wallpaper colour.
abstract class WallpaperAccentSource {
  /// The colour, or null when this phone cannot give one.
  Future<Color?> read();
}

/// Material You: the primary tone of the system palette for a dark surface.
/// Completes with null before Android 12 and on platforms without it.
class DynamicColorWallpaperSource implements WallpaperAccentSource {
  const DynamicColorWallpaperSource();

  /// Tone 80 is the primary colour Material 3 uses in dark themes.
  static const int tone = 80;

  @override
  Future<Color?> read() async {
    try {
      final palette = await DynamicColorPlugin.getCorePalette();
      return palette == null ? null : Color(palette.primary.get(tone));
    } catch (_) {
      return null;
    }
  }
}
