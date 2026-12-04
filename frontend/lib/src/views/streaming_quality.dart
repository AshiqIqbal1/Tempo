import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/audio/stream_quality.dart';
import 'package:frontend/src/audio/stream_quality_providers.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/page_header.dart';
import 'package:frontend/src/widgets/settings_group.dart';

/// What each quality is, in Settings.
String _qualityDetail(StreamQuality q) => switch (q) {
  StreamQuality.original => 'The file as it is, never re-encoded',
  _ => 'Opus ${q.kbps} kbps',
};

/// Settings > Streaming quality: one quality for mobile data and one for
/// Wi-Fi. Each choice applies at once and is kept for the next launch.
class StreamingQualityPage extends ConsumerWidget {
  const StreamingQualityPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(streamingSettingsProvider);
    final notifier = ref.read(streamingSettingsProvider.notifier);
    final c = context.colors;

    return Scaffold(
      body: SafeArea(
        child: ListView(
          children: [
            const PageHeader(title: 'Streaming quality'),
            SettingsGroup(
              label: 'Mobile quality',
              cardKey: const Key('streaming-group-mobile'),
              children: [
                for (final q in StreamQuality.values)
                  _QualityChoice(
                    key: Key('streaming-mobile-${q.name}'),
                    quality: q,
                    selected: settings.mobile == q,
                    onTap: () => notifier.setMobile(q),
                  ),
              ],
            ),
            SettingsGroup(
              label: 'Wi-Fi quality',
              cardKey: const Key('streaming-group-wifi'),
              children: [
                for (final q in StreamQuality.values)
                  _QualityChoice(
                    key: Key('streaming-wifi-${q.name}'),
                    quality: q,
                    selected: settings.wifi == q,
                    onTap: () => notifier.setWifi(q),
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
                'Applies to the next queue you start. A queue already playing '
                'keeps its quality.',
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

/// A radio row: one quality, with what it is under its name.
class _QualityChoice extends StatelessWidget {
  const _QualityChoice({
    super.key,
    required this.quality,
    required this.selected,
    required this.onTap,
  });

  final StreamQuality quality;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      child: SettingsRow(
        tall: true,
        title: quality.label,
        subtitle: _qualityDetail(quality),
        leading: Icon(
          selected
              ? Icons.radio_button_checked_rounded
              : Icons.radio_button_unchecked_rounded,
          color: selected ? context.accent.color : c.textTertiary,
        ),
        trailing: const SizedBox.shrink(),
        onTap: onTap,
      ),
    );
  }
}
