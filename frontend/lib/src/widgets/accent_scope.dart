import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/appearance.dart';
import 'package:tempo/src/theme/appearance_providers.dart';
import 'package:tempo/src/theme/theme.dart';

/// The accent for a cover's `accent` field (null, missing or malformed gives
/// the fallback).
TempoAccent accentFor(String? hex) => resolveAccent(hex);

/// The accent carried by a media item, from its `accent` extra.
TempoAccent accentOfItem(MediaItem? item) =>
    resolveAccent(readAccentField(item?.extras?['accent']));

/// Resolves a cover colour to the accent the Appearance setting asks for:
/// the cover, the wallpaper or the fixed colour. The wallpaper is only read
/// when it is the chosen source.
TempoAccent Function(String? coverHex) watchAccentResolver(WidgetRef ref) {
  final source = ref.watch(appearanceProvider.select((a) => a.accentSource));
  final preset = ref.watch(appearanceProvider.select((a) => a.accentPreset));
  final wallpaper = source == AccentSource.wallpaper
      ? ref.watch(wallpaperAccentProvider).valueOrNull
      : null;
  return (coverHex) => effectiveAccent(
    source: source,
    preset: preset,
    coverHex: coverHex,
    wallpaper: wallpaper,
  );
}

/// Re-tints the theme below [child] with [accent]: Material widgets that
/// follow the primary colour, and anything that reads `context.accent`.
class AccentScope extends StatelessWidget {
  const AccentScope({super.key, required this.accent, required this.child});

  final TempoAccent accent;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (theme.extension<TempoAccentTheme>()?.accent == accent) return child;
    return Theme(data: themeWithAccent(theme, accent), child: child);
  }
}

/// Tints the whole app with the accent for what is playing: the cover
/// colour, the wallpaper colour or the fixed one, as chosen in Appearance.
/// With nothing playing it is the fallback accent.
///
/// When the accent changes (the next song) it glides to the new colour over
/// [TempoMotion.accentGlide], unless Motion is off or the system's Remove
/// animations setting is on, in which case it changes at once.
class NowPlayingAccentScope extends ConsumerWidget {
  const NowPlayingAccentScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final handler = ref.watch(audioHandlerProvider);
    final resolve = watchAccentResolver(ref);
    return StreamBuilder<MediaItem?>(
      stream: handler.mediaItem,
      // The song that is already playing, so the first frame has its accent
      // and does not glide in from the fallback.
      initialData: handler.mediaItem.valueOrNull,
      builder: (context, snapshot) {
        final target = resolve(
          readAccentField(snapshot.data?.extras?['accent']),
        );
        return TweenAnimationBuilder<TempoAccent>(
          tween: _AccentTween(end: target),
          duration: context.motion(TempoTokens.motion.accentGlide),
          curve: Curves.easeInOut,
          child: child,
          builder: (context, accent, child) =>
              AccentScope(accent: accent, child: child!),
        );
      },
    );
  }
}

class _AccentTween extends Tween<TempoAccent> {
  _AccentTween({super.end});

  @override
  TempoAccent lerp(double t) => TempoAccent.lerp(begin ?? end!, end!, t);
}
