import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/models/playlist.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/views/playlist_detail.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:frontend/src/widgets/cover.dart';
import 'package:frontend/src/widgets/format.dart';
import 'package:frontend/src/widgets/state_view.dart';
import 'package:frontend/src/widgets/state_views.dart';

class PlaylistsView extends ConsumerStatefulWidget {
  const PlaylistsView({super.key, this.showBack = false});

  /// Shows a back arrow, for a list opened from another screen. The tab has
  /// none.
  final bool showBack;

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
    if (mounted) await _refresh();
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
    if (mounted) await _refresh();
  }

  void _showCreateDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New playlist'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            hintText: 'Playlist name',
            // The dialog is surface2, so the field sits one step lighter.
            fillColor: ctx.colors.surface3,
            focusedBorder: OutlineInputBorder(
              borderRadius: TempoTokens.radius.thumbAll,
              borderSide: BorderSide(color: ctx.accent.color),
            ),
          ),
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

  void _showDeleteDialog(PlaylistModel playlist) {
    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.colors;
        return AlertDialog(
          title: const Text('Delete playlist?'),
          content: Text(
            'Delete "${playlist.name}"? The songs stay in your library.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: c.danger,
                foregroundColor: c.onAccentDark,
              ),
              onPressed: () {
                Navigator.pop(ctx);
                _delete(playlist);
              },
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _open(PlaylistModel playlist) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PlaylistDetailView(playlist: playlist)),
    );
    if (mounted) await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: SafeArea(bottom: false, child: _content(context)),
    );
  }

  Widget _content(BuildContext context) {
    final value = ref.watch(
      playlistsProvider(ref.watch(currentServerProvider)),
    );
    if (value.hasValue) return _list(context, value.requireValue);
    return Column(
      children: [
        _Header(showBack: widget.showBack),
        Expanded(
          child: asyncView(
            value,
            error: (error) => ErrorView(
              title: "Can't load playlists",
              error: error,
              onRetry: () => ref.invalidate(_playlists),
            ),
            data: (_) => const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }

  Widget _list(BuildContext context, List<PlaylistModel> playlists) {
    final c = context.colors;

    if (playlists.isEmpty) {
      return Column(
        children: [
          _Header(showBack: widget.showBack),
          Expanded(
            child: TempoStateView(
              icon: Icons.queue_music_rounded,
              title: 'No playlists yet',
              body: 'Playlists you make will show up here.',
              actions: [
                PillButton(
                  label: 'Create one',
                  icon: Icons.add_rounded,
                  onPressed: _showCreateDialog,
                ),
              ],
            ),
          ),
        ],
      );
    }

    const sp = TempoTokens.space;
    final cells = playlists.length + 1; // every playlist, then New playlist
    final rows = (cells + 1) ~/ 2;

    Widget cell(int i) {
      if (i < playlists.length) {
        final playlist = playlists[i];
        return _PlaylistTile(
          playlist: playlist,
          onTap: () => _open(playlist),
          onLongPress: () => _showDeleteDialog(playlist),
        );
      }
      if (i == playlists.length) {
        return _NewPlaylistTile(onTap: _showCreateDialog);
      }
      return const SizedBox.shrink();
    }

    return RefreshIndicator(
      color: context.accent.color,
      backgroundColor: c.surface2,
      onRefresh: _refresh,
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: _Header(
              count: playlists.length,
              onAdd: _showCreateDialog,
              showBack: widget.showBack,
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.only(
              left: TempoTokens.size.gutter,
              right: TempoTokens.size.gutter,
              bottom: sp.lg,
            ),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate((context, row) {
                return Padding(
                  padding: EdgeInsets.only(bottom: sp.md),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: cell(row * 2)),
                      SizedBox(width: sp.sm),
                      Expanded(child: cell(row * 2 + 1)),
                    ],
                  ),
                );
              }, childCount: rows),
            ),
          ),
        ],
      ),
    );
  }
}

/// "3 playlists" in small capitals above the screen title, and the add
/// button at the end of the row. [count] is null until the list is known.
class _Header extends StatelessWidget {
  const _Header({this.count, this.onAdd, this.showBack = false});

  final int? count;
  final VoidCallback? onAdd;
  final bool showBack;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;
    final n = count;
    final add = onAdd;

    final header = Padding(
      padding: EdgeInsets.fromLTRB(
        TempoTokens.size.gutter,
        sp.xs,
        add == null ? TempoTokens.size.gutter : sp.xxs,
        sp.md,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (n != null)
                  Text(
                    countLabel(n, 'playlist').toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.label.copyWith(color: c.textSecondary),
                  ),
                Semantics(
                  header: true,
                  child: Text(
                    'Playlists',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.displayLarge.copyWith(color: c.text),
                  ),
                ),
              ],
            ),
          ),
          if (add != null)
            IconButton(
              tooltip: 'New playlist',
              onPressed: add,
              icon: const Icon(Icons.add_rounded),
            ),
        ],
      ),
    );

    if (!showBack) return header;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: sp.xs),
          child: IconButton(
            tooltip: 'Back',
            onPressed: () => Navigator.maybePop(context),
            icon: const Icon(Icons.arrow_back_rounded),
          ),
        ),
        header,
      ],
    );
  }
}

/// A playlist has no cover art of its own, so its tile is the accent tile a
/// cover shows while it loads, tinted with the accent of the screen.
class _PlaylistTile extends StatelessWidget {
  const _PlaylistTile({
    required this.playlist,
    required this.onTap,
    required this.onLongPress,
  });

  final PlaylistModel playlist;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const r = TempoTokens.radius;
    const sp = TempoTokens.space;
    final c = context.colors;
    final count = countLabel(playlist.trackCount, 'track');

    return Semantics(
      button: true,
      label: '${playlist.name}, $count',
      onLongPressHint: 'Delete playlist',
      excludeSemantics: true,
      onTap: onTap,
      onLongPress: onLongPress,
      child: InkWell(
        key: Key('playlist-tile-${playlist.id}'),
        borderRadius: r.cardAll,
        onTap: onTap,
        onLongPress: onLongPress,
        excludeFromSemantics: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: TempoCover(
                url: null,
                accent: context.accent.hex,
                radius: r.cardAll,
              ),
            ),
            SizedBox(height: sp.sm),
            Text(
              playlist.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.cardTitle.copyWith(color: c.text),
            ),
            Text(
              count,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.bodySmall.copyWith(color: c.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

/// The last tile of the grid: an outline with a plus.
class _NewPlaylistTile extends StatelessWidget {
  const _NewPlaylistTile({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const r = TempoTokens.radius;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final c = context.colors;

    return Semantics(
      button: true,
      label: 'New playlist',
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        key: const Key('new-playlist-tile'),
        borderRadius: r.cardAll,
        onTap: onTap,
        excludeFromSemantics: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DecoratedBox(
              key: const Key('new-playlist-outline'),
              decoration: BoxDecoration(
                borderRadius: r.cardAll,
                border: Border.fromBorderSide(BorderSide(color: c.outline)),
              ),
              child: SizedBox(
                width: double.infinity,
                height: z.mosaicSmall,
                child: Center(
                  child: Icon(
                    Icons.add_rounded,
                    size: z.iconMedium,
                    color: c.textSecondary,
                  ),
                ),
              ),
            ),
            SizedBox(height: sp.sm),
            Text(
              'New playlist',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.cardTitle.copyWith(color: c.text),
            ),
          ],
        ),
      ),
    );
  }
}
