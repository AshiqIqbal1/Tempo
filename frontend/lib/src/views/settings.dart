import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/audio/eq_store.dart';
import 'package:tempo/src/audio/stream_quality_providers.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/data/library_repository.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/artist_photos.dart';
import 'package:tempo/src/services/server_config.dart';
import 'package:tempo/src/theme/appearance_providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/appearance.dart';
import 'package:tempo/src/views/assistant/voice_settings.dart';
import 'package:tempo/src/views/connect_server.dart';
import 'package:tempo/src/views/streaming_quality.dart';
import 'package:tempo/src/widgets/equalizer.dart';
import 'package:tempo/src/widgets/settings_group.dart';
import 'package:tempo/src/widgets/state_views.dart';

/// Settings: Equalizer, Appearance, the library scan, the server and the
/// signed-in account, in grouped cards.
class SettingsView extends ConsumerStatefulWidget {
  const SettingsView({super.key});

  @override
  ConsumerState<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends ConsumerState<SettingsView> {
  String _equalizer = 'Off';
  bool _scanning = false;
  bool _savingPhotos = false;
  bool _refreshingPhotos = false;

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
      useRootNavigator: true,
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

  void _openVoice() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const VoiceSettingsPage()));
  }

  void _openAppearance() {
    Navigator.of(
      context,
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

  /// Turning artist photos on sends artist names to an outside service, so it
  /// asks first and says what is sent. Turning them off asks nothing.
  Future<void> _setArtistPhotos(bool on) async {
    if (on) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Fetch artist photos?'),
          content: const Text(
            'Your server will send the names of your artists to Deezer, an '
            'outside service, to fetch their pictures. Nothing else is sent: '
            'no song titles, files or listening history.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const Key('confirm-artist-photos'),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Turn on'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    setState(() => _savingPhotos = true);
    try {
      await ref.read(libraryRepositoryProvider).setArtistPhotos(enabled: on);
      ref.invalidate(artistPhotosStatusProvider);
      if (mounted && on) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Looking up artist photos. Pull to refresh the Library to see them.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) showErrorSnackBar(context, e);
    }
    if (mounted) setState(() => _savingPhotos = false);
  }

  Future<void> _refreshArtistPhotos() async {
    setState(() => _refreshingPhotos = true);
    try {
      final result = await ref
          .read(libraryRepositoryProvider)
          .refreshArtistPhotos();
      ref.invalidate(artistPhotosStatusProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result == PhotoRefresh.alreadyRunning
                  ? 'Photos are already being looked up'
                  : 'Looking up artist photos. Pull to refresh the Library to see them.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) showErrorSnackBar(context, e);
    }
    if (mounted) setState(() => _refreshingPhotos = false);
  }

  Future<void> _confirmSignOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out of Tempo?'),
        content: const Text('You will need to sign in again to listen.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm-sign-out'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (confirmed == true) await ref.read(authProvider.notifier).signOut();
  }

  void _openServer(Uri? server) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ConnectServerView(initialUrl: server),
      ),
    );
  }

  /// The admin's artist photo switch, a refresh row once it is on, and a note
  /// that says what turning it on sends. [value] is what the server said.
  List<Widget> _artistPhotosGroup(AsyncValue<ArtistPhotosStatus> value) {
    final status = value.valueOrNull;
    final enabled = status?.enabled ?? false;
    final c = context.colors;
    return [
      SettingsGroup(
        label: 'Artist photos',
        cardKey: const Key('settings-group-ArtistPhotos'),
        children: [
          SettingsRow(
            key: const Key('settings-row-artist-photos'),
            icon: Icons.face_rounded,
            title: 'Fetch artist photos',
            subtitle: status == null
                ? (value.hasError
                      ? 'Could not read this setting'
                      : 'Checking...')
                : 'Look artists up at Deezer. Off by default.',
            onTap: status == null || _savingPhotos
                ? null
                : () => _setArtistPhotos(!enabled),
            trailing: Switch(
              key: const Key('settings-switch-artist-photos'),
              value: enabled,
              onChanged: status == null || _savingPhotos
                  ? null
                  : _setArtistPhotos,
            ),
          ),
          if (status != null && enabled)
            SettingsRow(
              key: const Key('settings-row-artist-photos-refresh'),
              icon: _refreshingPhotos ? null : Icons.refresh_rounded,
              leading: _refreshingPhotos
                  ? SizedBox.square(
                      dimension: TempoTokens.size.icon,
                      child: CircularProgressIndicator(
                        strokeWidth: TempoTokens.size.spinnerStroke,
                      ),
                    )
                  : null,
              title: 'Refresh photos',
              subtitle: status.summary,
              onTap: _refreshingPhotos ? null : _refreshArtistPhotos,
            ),
        ],
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(
          TempoTokens.size.gutter,
          TempoTokens.space.xs,
          TempoTokens.size.gutter,
          0,
        ),
        child: Text(
          key: const Key('settings-note-artist-photos'),
          'Turning this on sends the names of your artists to Deezer '
          '(deezer.com), an outside service, to fetch their pictures. '
          'Nothing else is sent.',
          style: TempoTokens.type.bodySmall.copyWith(color: c.textSecondary),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accentName = ref.watch(
      appearanceProvider.select(
        (a) => accentSummary(a.accentSource, a.accentPreset),
      ),
    );
    final server = ref.watch(serverUrlProvider);
    final streaming = ref.watch(streamingSettingsProvider);
    final auth = ref.watch(authProvider);
    final assistantOn = ref.watch(
      assistantAvailabilityProvider.select((a) => a.visible),
    );
    final assistant = ref.watch(assistantSettingsProvider);
    // The artist photo setting is the admin's, so a member's phone neither
    // shows it nor asks the server for it.
    final isAdmin = auth is SignedIn && auth.session.isAdmin;
    final photos = isAdmin ? ref.watch(artistPhotosStatusProvider) : null;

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
        if (assistantOn)
          SettingsGroup(
            label: 'Assistant',
            cardKey: const Key('settings-group-Assistant'),
            children: [
              SettingsRow(
                key: const Key('settings-row-voice'),
                icon: Icons.record_voice_over_outlined,
                title: 'Voice',
                subtitle: assistant.voiceName ?? 'Phone default',
                onTap: _openVoice,
              ),
              SettingsRow(
                key: const Key('settings-row-spoken'),
                icon: Icons.volume_up_outlined,
                title: 'Spoken replies',
                subtitle: 'Say the answer aloud in voice mode',
                onTap: () => ref
                    .read(assistantSettingsProvider.notifier)
                    .setSpokenReplies(!assistant.spokenReplies),
                trailing: Switch(
                  key: const Key('settings-switch-spoken'),
                  value: assistant.spokenReplies,
                  onChanged: ref
                      .read(assistantSettingsProvider.notifier)
                      .setSpokenReplies,
                ),
              ),
              SettingsRow(
                key: const Key('settings-row-captions'),
                icon: Icons.closed_caption_outlined,
                title: 'Captions',
                subtitle: 'Show the words in voice mode',
                onTap: () => ref
                    .read(assistantSettingsProvider.notifier)
                    .setCaptions(!assistant.captions),
                trailing: Switch(
                  key: const Key('settings-switch-captions'),
                  value: assistant.captions,
                  onChanged: ref
                      .read(assistantSettingsProvider.notifier)
                      .setCaptions,
                ),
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
              subtitle: accentName,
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
        if (photos != null) ..._artistPhotosGroup(photos),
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
        if (auth case SignedIn(:final session))
          SettingsGroup(
            label: 'Account',
            cardKey: const Key('settings-group-Account'),
            children: [
              SettingsRow(
                key: const Key('settings-row-account'),
                icon: Icons.person_outline_rounded,
                title: 'Signed in as ${session.username}',
                subtitle: session.isAdmin ? 'Administrator' : 'Member',
              ),
              SettingsRow(
                key: const Key('settings-row-sign-out'),
                icon: Icons.logout_rounded,
                title: 'Sign out',
                subtitle: 'Stop using this server on this phone',
                onTap: _confirmSignOut,
              ),
            ],
          ),
        SizedBox(height: TempoTokens.space.lg),
      ],
    );
  }
}
