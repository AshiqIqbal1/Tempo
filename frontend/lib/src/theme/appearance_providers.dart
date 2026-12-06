import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/theme/appearance.dart';

/// Where Appearance is saved. `main()` overrides this with shared
/// preferences; without an override nothing is kept between launches.
final appearanceStorageProvider = Provider<AppearanceStorage>(
  (ref) => MemoryAppearanceStorage(),
);

/// The Appearance choices. Changing one updates the app at once and saves it.
final appearanceProvider = NotifierProvider<AppearanceNotifier, Appearance>(
  AppearanceNotifier.new,
);

class AppearanceNotifier extends Notifier<Appearance> {
  @override
  Appearance build() => ref.watch(appearanceStorageProvider).read();

  Future<void> setAccentSource(AccentSource source) {
    // Choosing the wallpaper asks again, so a changed wallpaper is picked up.
    if (source == AccentSource.wallpaper) {
      ref.invalidate(wallpaperAccentProvider);
    }
    return _set(state.copyWith(accentSource: source));
  }

  /// Picks a colour: chooses "A colour you pick" and that colour in one go.
  Future<void> pickAccentColour(AccentPreset preset) => _set(
    state.copyWith(accentSource: AccentSource.fixed, accentPreset: preset),
  );

  Future<void> setPureBlack(bool on) => _set(state.copyWith(pureBlack: on));

  Future<void> setMotion(bool on) => _set(state.copyWith(motion: on));

  Future<void> _set(Appearance next) {
    if (next == state) return Future.value();
    state = next;
    return ref.read(appearanceStorageProvider).write(next);
  }
}

/// Where the wallpaper colour comes from. Tests swap this.
final wallpaperAccentSourceProvider = Provider<WallpaperAccentSource>(
  (ref) => const DynamicColorWallpaperSource(),
);

/// The wallpaper colour, or null when this phone cannot give one (before
/// Android 12). Read lazily: only when something watches it.
final wallpaperAccentProvider = FutureProvider<Color?>(
  (ref) => ref.watch(wallpaperAccentSourceProvider).read(),
);
