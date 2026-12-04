import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/audio/eq_store.dart';
import 'package:frontend/src/audio/stream_quality_providers.dart';
import 'package:frontend/src/data/library_repository.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/services/server_config.dart';
import 'package:frontend/src/theme/appearance_providers.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/views/appearance.dart';
import 'package:frontend/src/views/connect_server.dart';
import 'package:frontend/src/views/streaming_quality.dart';
import 'package:frontend/src/widgets/equalizer.dart';
import 'package:frontend/src/widgets/settings_group.dart';
import 'package:frontend/src/widgets/state_views.dart';

/// Settings: Equalizer, Appearance, the library scan and the server, in
/// grouped cards.
class SettingsView extends ConsumerStatefulWidget {
  const SettingsView({super.key});

  @override
  ConsumerState<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends ConsumerState<SettingsView> {
  String _equalizer = 'Off';
  bool _scanning = false;

  @override
  void initState() {
    super.initState();
    _loadEqualizer();
  }

  /// "Off", or "On · Rock": what the Equalizer sheet saved.
  Future<void> _loadEqualizer() async {
    final saved = await ref.read(eqStoreProvider).load();
    if (mounted) {
      setState(
        () => _equalizer = saved.enabled ? 'On · ${saved.preset}' : 'Off',
      );
    }
  }

  Future<void> _openEqualizer() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const EqualizerSheet(),
    );
    if (mounted) _loadEqualizer();
  }

  void _openStreaming() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const StreamingQualityPage()),
    );
  }

  void _openAppearance() {
    // On the root navigator, so the system back button leaves it.
    Navigator.of(
      context,
      rootNavigator: true,
    ).push(MaterialPageRoute<void>(builder: (_) => const AppearancePage()));
  }

  Future<void> _triggerScan() async {
    setState(() => _scanning = true);
    try {
      final result = await ref.read(libraryRepositoryProvider).scan();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result == ScanStart.alreadyRunning
                  ? 'A scan is already running'
                  : 'Scan started. Pull to refresh the library.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) showErrorSnackBar(context, e);
    }
    if (mounted) setState(() => _scanning = false);
  }

  void _openServer(Uri? server) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ConnectServerView(initialUrl: server),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final source = ref.watch(appearanceProvider.select((a) => a.accentSource));
    final server = ref.watch(serverUrlProvider);
    final streaming = ref.watch(streamingSettingsProvider);

    return ListView(
      children: [
        SafeArea(
          bottom: false,
          child: Padding(
            padding: EdgeInsets.only(
              left: TempoTokens.size.gutter,
              top: TempoTokens.space.sm,
              right: TempoTokens.size.gutter,
            ),
            child: Semantics(
              header: true,
              child: Text(
                'Settings',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TempoTokens.type.displayLarge.copyWith(color: c.text),
              ),
            ),
          ),
        ),
        SettingsGroup(
          label: 'Playback',
          cardKey: const Key('settings-group-Playback'),
          children: [
            SettingsRow(
              key: const Key('settings-row-equalizer'),
              icon: Icons.equalizer_rounded,
              title: 'Equalizer',
              subtitle: _equalizer,
              onTap: _openEqualizer,
            ),
            SettingsRow(
              key: const Key('settings-row-streaming'),
              icon: Icons.data_usage_rounded,
              title: 'Streaming quality',
              subtitle:
                  'Mobile ${streaming.mobile.label} · '
                  'Wi-Fi ${streaming.wifi.label}',
              onTap: _openStreaming,
            ),
          ],
        ),
        SettingsGroup(
          label: 'Appearance',
          cardKey: const Key('settings-group-Appearance'),
          children: [
            SettingsRow(
              key: const Key('settings-row-appearance'),
              icon: Icons.palette_outlined,
              title: 'Appearance',
              subtitle: accentSourceName(source),
              onTap: _openAppearance,
            ),
          ],
        ),
        SettingsGroup(
          label: 'Library',
          cardKey: const Key('settings-group-Library'),
          children: [
            SettingsRow(
              key: const Key('settings-row-scan'),
              icon: _scanning ? null : Icons.sync_rounded,
              leading: _scanning
                  ? SizedBox.square(
                      dimension: TempoTokens.size.icon,
                      child: CircularProgressIndicator(
                        strokeWidth: TempoTokens.size.spinnerStroke,
                      ),
                    )
                  : null,
              title: 'Rescan library',
              subtitle: 'Scan for new music files',
              onTap: _scanning ? null : _triggerScan,
            ),
          ],
        ),
        SettingsGroup(
          label: 'Server',
          cardKey: const Key('settings-group-Server'),
          children: [
            SettingsRow(
              key: const Key('settings-row-server'),
              icon: Icons.dns_outlined,
              title: 'Server',
              subtitle: server?.toString() ?? 'Not connected',
              onTap: () => _openServer(server),
            ),
          ],
        ),
        SizedBox(height: TempoTokens.space.lg),
      ],
    );
  }
}
