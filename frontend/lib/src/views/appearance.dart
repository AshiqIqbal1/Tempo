import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/theme/appearance.dart';
import 'package:frontend/src/theme/appearance_providers.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/accent_scope.dart';
import 'package:frontend/src/widgets/page_header.dart';
import 'package:frontend/src/widgets/settings_group.dart';

/// What each accent source is called in Settings.
String accentSourceName(AccentSource source) => switch (source) {
  AccentSource.cover => 'Cover colour',
  AccentSource.wallpaper => 'Wallpaper colour',
  AccentSource.fixed => 'Tempo orange',
};

/// Settings > Appearance: where the accent comes from, a pure black
/// background, and whether colour glides between songs. Each choice applies
/// at once and is kept for the next launch.
class AppearancePage extends ConsumerWidget {
  const AppearancePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    final notifier = ref.read(appearanceProvider.notifier);
    final wallpaper = ref.watch(wallpaperAccentProvider);
    final handler = ref.read(audioHandlerProvider);
    final c = context.colors;

    // null while it loads and on a phone without Material You.
    final wallpaperAccent = wallpaper.valueOrNull;
    final wallpaperMissing = wallpaper.hasValue && wallpaperAccent == null;

    return Scaffold(
      body: SafeArea(
        child: ListView(
          children: [
            const PageHeader(title: 'Appearance'),
            SettingsGroup(
              label: 'Accent colour',
              cardKey: const Key('appearance-group-accent'),
              children: [
                StreamBuilder<MediaItem?>(
                  stream: handler.mediaItem,
                  initialData: handler.mediaItem.valueOrNull,
                  builder: (context, snap) => _AccentChoice(
                    key: const Key('accent-cover'),
                    title: accentSourceName(AccentSource.cover),
                    subtitle: "Follows the song that's playing",
                    selected: appearance.accentSource == AccentSource.cover,
                    swatch: accentOfItem(snap.data).color,
                    onTap: () => notifier.setAccentSource(AccentSource.cover),
                  ),
                ),
                _AccentChoice(
                  key: const Key('accent-wallpaper'),
                  title: accentSourceName(AccentSource.wallpaper),
                  subtitle: wallpaperMissing
                      ? 'Not available on this phone, uses the cover colour'
                      : 'Material You, Android 12 and later',
                  selected: appearance.accentSource == AccentSource.wallpaper,
                  swatch: wallpaperAccent == null
                      ? null
                      : resolveAccentColor(wallpaperAccent).color,
                  onTap: () => notifier.setAccentSource(AccentSource.wallpaper),
                ),
                _AccentChoice(
                  key: const Key('accent-fixed'),
                  title: accentSourceName(AccentSource.fixed),
                  subtitle: 'Always #FF5A36',
                  selected: appearance.accentSource == AccentSource.fixed,
                  swatch: c.fallbackAccent,
                  onTap: () => notifier.setAccentSource(AccentSource.fixed),
                ),
              ],
            ),
            SettingsGroup(
              label: 'Background',
              cardKey: const Key('appearance-group-background'),
              children: [
                _SwitchChoice(
                  key: const Key('appearance-pure-black'),
                  title: 'Pure black',
                  subtitle: 'Darker panels, saves a little battery on OLED',
                  value: appearance.pureBlack,
                  onChanged: notifier.setPureBlack,
                ),
              ],
            ),
            SettingsGroup(
              label: 'Motion',
              cardKey: const Key('appearance-group-motion'),
              children: [
                _SwitchChoice(
                  key: const Key('appearance-motion'),
                  title: 'Colour glides between songs',
                  subtitle: 'About 0.4 s instead of an instant change',
                  value: appearance.motion,
                  onChanged: notifier.setMotion,
                ),
              ],
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                TempoTokens.size.gutter,
                TempoTokens.space.sm,
                TempoTokens.size.gutter,
                TempoTokens.space.lg,
              ),
              child: Text(
                "Android's Remove animations setting turns all motion here off.",
                style: TempoTokens.type.caption.copyWith(
                  color: c.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A radio row: which source the accent comes from, with its colour as a dot.
class _AccentChoice extends StatelessWidget {
  const _AccentChoice({
    super.key,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.swatch,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final Color? swatch;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dot = swatch;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      child: SettingsRow(
        tall: true,
        title: title,
        subtitle: subtitle,
        leading: Icon(
          selected
              ? Icons.radio_button_checked_rounded
              : Icons.radio_button_unchecked_rounded,
          color: selected ? context.accent.color : c.textTertiary,
        ),
        trailing: dot == null
            ? null
            : SizedBox.square(
                dimension: TempoTokens.size.swatch,
                child: DecoratedBox(
                  key: const Key('accent-dot'),
                  decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                ),
              ),
        onTap: onTap,
      ),
    );
  }
}

/// A row with a switch. The whole row toggles it.
class _SwitchChoice extends StatelessWidget {
  const _SwitchChoice({
    super.key,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SettingsRow(
      tall: true,
      title: title,
      subtitle: subtitle,
      trailing: Switch(value: value, onChanged: onChanged),
      onTap: () => onChanged(!value),
    );
  }
}
