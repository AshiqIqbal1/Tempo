import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/data/library_repository.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/services/server_config.dart';
import 'package:frontend/src/views/connect_server.dart';
import 'package:frontend/src/widgets/equalizer.dart';
import 'package:frontend/src/widgets/state_views.dart';

class SettingsView extends StatelessWidget {
  const SettingsView({super.key});

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      slivers: [
        SliverAppBar(
          backgroundColor: const Color(0xFF0A0A0A),
          surfaceTintColor: Colors.transparent,
          pinned: true,
          expandedHeight: 100,
          flexibleSpace: FlexibleSpaceBar(
            titlePadding: const EdgeInsets.only(left: 20, bottom: 16),
            title: const Text(
              'Settings',
              style: TextStyle(
                color: Colors.white,
                fontSize: 28,
                fontWeight: FontWeight.w800,
              ),
            ),
            background: const ColoredBox(color: Color(0xFF0A0A0A)),
          ),
        ),
        SliverToBoxAdapter(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.equalizer, color: Colors.white70),
                title: const Text(
                  'Equalizer',
                  style: TextStyle(color: Colors.white),
                ),
                subtitle: Text(
                  'Adjust sound frequencies',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.5),
                    fontSize: 12,
                  ),
                ),
                trailing: Icon(
                  Icons.chevron_right,
                  color: Colors.white.withValues(alpha: 0.3),
                ),
                onTap: () => showModalBottomSheet(
                  context: context,
                  backgroundColor: Colors.transparent,
                  builder: (_) => const EqualizerSheet(),
                ),
              ),
              _ScanTile(),
              const _ServerTile(),
            ],
          ),
        ),
      ],
    );
  }
}

class _ServerTile extends ConsumerWidget {
  const _ServerTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final server = ref.watch(serverUrlProvider);
    return ListTile(
      leading: const Icon(Icons.dns_outlined, color: Colors.white70),
      title: const Text('Server', style: TextStyle(color: Colors.white)),
      subtitle: Text(
        server?.toString() ?? 'Not connected',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: Colors.white.withValues(alpha: 0.5),
          fontSize: 12,
        ),
      ),
      trailing: Icon(
        Icons.chevron_right,
        color: Colors.white.withValues(alpha: 0.3),
      ),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ConnectServerView(initialUrl: server),
        ),
      ),
    );
  }
}

class _ScanTile extends ConsumerStatefulWidget {
  @override
  ConsumerState<_ScanTile> createState() => _ScanTileState();
}

class _ScanTileState extends ConsumerState<_ScanTile> {
  bool _scanning = false;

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

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: _scanning
          ? const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.refresh, color: Colors.white70),
      title: const Text(
        'Rescan Library',
        style: TextStyle(color: Colors.white),
      ),
      subtitle: Text(
        'Scan for new music files',
        style: TextStyle(
          color: Colors.white.withValues(alpha: 0.5),
          fontSize: 12,
        ),
      ),
      trailing: Icon(
        Icons.chevron_right,
        color: Colors.white.withValues(alpha: 0.3),
      ),
      onTap: _scanning ? null : _triggerScan,
    );
  }
}
