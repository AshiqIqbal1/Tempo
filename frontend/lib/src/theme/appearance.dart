import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:frontend/src/theme/accent.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where the accent colour comes from (Settings > Appearance).
enum AccentSource {
  /// The cover of the song that is playing.
  cover,

  /// The phone's wallpaper (Material You), on Android 12 and later. On an
  /// older phone this is the cover colour.
  wallpaper,

  /// Always the fallback accent, #FF5A36.
  fixed,
}

/// The three Appearance choices.
@immutable
class Appearance {
  const Appearance({
    this.accentSource = AccentSource.cover,
    this.pureBlack = false,
    this.motion = true,
  });

  final AccentSource accentSource;

  /// A #000000 background for OLED screens.
  final bool pureBlack;

  /// Animations on. Off turns off the accent glide and the cover fade-in.
  /// Android's own Remove animations setting is honoured on top of this.
  final bool motion;

  Appearance copyWith({
    AccentSource? accentSource,
    bool? pureBlack,
    bool? motion,
  }) => Appearance(
    accentSource: accentSource ?? this.accentSource,
    pureBlack: pureBlack ?? this.pureBlack,
    motion: motion ?? this.motion,
  );

  @override
  bool operator ==(Object other) =>
      other is Appearance &&
      other.accentSource == accentSource &&
      other.pureBlack == pureBlack &&
      other.motion == motion;

  @override
  int get hashCode => Object.hash(accentSource, pureBlack, motion);

  @override
  String toString() =>
      'Appearance(${accentSource.name}, pureBlack: $pureBlack, '
      'motion: $motion)';
}

/// Shared preferences keys for [Appearance].
abstract final class AppearanceKeys {
  static const accentSource = 'appearance.accent_source';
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
    final black = _prefs.get(AppearanceKeys.pureBlack);
    final motion = _prefs.get(AppearanceKeys.motion);
    return Appearance(
      accentSource: AccentSource.values.firstWhere(
        (s) => s.name == source,
        orElse: () => d.accentSource,
      ),
      pureBlack: black is bool ? black : d.pureBlack,
      motion: motion is bool ? motion : d.motion,
    );
  }

  @override
  Future<void> write(Appearance a) async {
    await Future.wait([
      _prefs.setString(AppearanceKeys.accentSource, a.accentSource.name),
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
/// [coverHex] is the playing song's `accent` field. [wallpaper] is the
/// phone's wallpaper colour, or null when it is not available (before
/// Android 12), in which case the wallpaper choice shows the cover colour.
/// Every source goes through [resolveAccent], so contrast and the fallback
/// rules are the same whichever one is chosen.
TempoAccent effectiveAccent({
  required AccentSource source,
  String? coverHex,
  Color? wallpaper,
}) => switch (source) {
  AccentSource.cover => resolveAccent(coverHex),
  AccentSource.fixed => resolveAccent(null),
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
