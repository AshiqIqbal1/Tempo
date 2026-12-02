import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/models/playlist.dart';
import 'package:frontend/src/views/playlist_detail.dart';
import 'package:frontend/src/widgets/state_views.dart';

class PlaylistsView extends ConsumerStatefulWidget {
  const PlaylistsView({super.key});

  @override
  ConsumerState<PlaylistsView> createState() => _PlaylistsViewState();
}

class _PlaylistsViewState extends ConsumerState<PlaylistsView> {
  AutoDisposeFutureProvider<List<PlaylistModel>> get _playlists =>
      playlistsProvider(ref.read(currentServerProvider));

  Future<void> _refresh() async {
    try {
      final _ = await ref.refresh(_playlists.future);
    } catch (e) {
      if (mounted) showErrorSnackBar(context, e);
    }
  }

  Future<void> _create(String name) async {
    try {
      await ref.read(playlistRepositoryProvider).create(name);
    } catch (e) {
      if (mounted) {
        showErrorSnackBar(context, e, prefix: 'Could not create playlist');
      }
      return;
    }
    if (mounted) ref.invalidate(_playlists);
  }

  Future<void> _delete(PlaylistModel playlist) async {
    try {
      await ref.read(playlistRepositoryProvider).delete(playlist.id);
    } catch (e) {
      if (mounted) {
        showErrorSnackBar(context, e, prefix: 'Could not delete playlist');
      }
      return;
    }
    if (mounted) ref.invalidate(_playlists);
  }

  void _showCreateDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text('New Playlist'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Playlist name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final name = controller.text.trim();
              if (name.isEmpty) return;
              Navigator.pop(ctx);
              _create(name);
            },
            child: const Text('Create'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return asyncView(
      ref.watch(playlistsProvider(ref.watch(currentServerProvider))),
      error: (error) => ErrorView(
        title: 'Could not load playlists',
        error: error,
        onRetry: () => ref.invalidate(_playlists),
      ),
      data: _list,
    );
  }

  Widget _list(List<PlaylistModel> playlists) {
    return RefreshIndicator(
      color: Colors.white,
      backgroundColor: const Color(0xFF1A1A1A),
      onRefresh: _refresh,
      child: CustomScrollView(
        slivers: [
          SliverAppBar(
            backgroundColor: const Color(0xFF0A0A0A),
            surfaceTintColor: Colors.transparent,
            pinned: true,
            expandedHeight: 100,
            flexibleSpace: FlexibleSpaceBar(
              titlePadding: const EdgeInsets.only(left: 20, bottom: 16),
              title: const Text(
                'Playlists',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                ),
              ),
              background: const ColoredBox(color: Color(0xFF0A0A0A)),
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.add, color: Colors.white),
                onPressed: _showCreateDialog,
              ),
              const SizedBox(width: 8),
            ],
          ),
          if (playlists.isEmpty)
            SliverFillRemaining(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.queue_music,
                      color: Colors.white.withValues(alpha: 0.2),
                      size: 64,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'No playlists yet',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.4),
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.tonal(
                      onPressed: _showCreateDialog,
                      child: const Text('Create one'),
                    ),
                  ],
                ),
              ),
            )
          else
            SliverList(
              delegate: SliverChildBuilderDelegate((context, index) {
                final playlist = playlists[index];
                return InkWell(
                  onTap: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => PlaylistDetailView(playlist: playlist),
                      ),
                    );
                    if (mounted) ref.invalidate(_playlists);
                  },
                  onLongPress: () => _showDeleteDialog(playlist),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 56,
                          height: 56,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(
                            Icons.queue_music,
                            color: Colors.white54,
                            size: 28,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                playlist.name,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${playlist.trackCount} tracks',
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.5),
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(
                          Icons.chevron_right,
                          color: Colors.white.withValues(alpha: 0.3),
                        ),
                      ],
                    ),
                  ),
                );
              }, childCount: playlists.length),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 96)),
        ],
      ),
    );
  }

  void _showDeleteDialog(PlaylistModel playlist) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text('Delete playlist?'),
        content: Text('Delete "${playlist.name}"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () {
              Navigator.pop(ctx);
              _delete(playlist);
            },
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }
}
