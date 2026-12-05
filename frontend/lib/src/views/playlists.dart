import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/playlist.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/playlist_detail.dart';
import 'package:tempo/src/views/smart_playlist_editor.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/format.dart';
import 'package:tempo/src/widgets/sheet_handle.dart';
import 'package:tempo/src/widgets/smart_badge.dart';
import 'package:tempo/src/widgets/state_view.dart';
import 'package:tempo/src/widgets/state_views.dart';

class PlaylistsView extends ConsumerStatefulWidget {
  const PlaylistsView({super.key, this.showBack = false});

  /// Shows a back arrow, for a list opened from another screen. The tab has
  /// none.
  final bool showBack;

  @override
  ConsumerState<PlaylistsView> createState() => _PlaylistsViewState();
}

class _PlaylistsViewState extends ConsumerState<PlaylistsView> {
  /// Loads both lists again: the tab's own list follows them.
  void _invalidate() {
    final server = ref.read(currentServerProvider);
    ref.invalidate(playlistsProvider(server));
    ref.invalidate(smartPlaylistsProvider(server));
  }

  Future<void> _refresh() async {
    try {
      _invalidate();
      final _ = await ref.refresh(
        playlistTabProvider(ref.read(currentServerProvider)).future,
      );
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
    final repository = ref.read(playlistRepositoryProvider);
    try {
      if (playlist.smart) {
        await repository.deleteSmart(playlist.id);
      } else {
        await repository.delete(playlist.id);
      }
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

  /// Opens the editor, for a new smart playlist or for [playlist]'s rules, and
  /// reloads the list when something was saved.
  Future<void> _edit([PlaylistModel? playlist]) async {
    final saved = await Navigator.push<PlaylistModel>(
      context,
      MaterialPageRoute(
        builder: (_) => SmartPlaylistEditor(playlist: playlist),
      ),
    );
    if (saved != null && mounted) await _refresh();
  }

  /// What a long press does: delete an ordinary playlist (after asking),
  /// offer to edit or delete a smart playlist of the reader's, and nothing for
  /// a built-in one, which can be neither.
  VoidCallback? _longPress(PlaylistModel playlist) {
    if (playlist.builtIn) return null;
    if (!playlist.smart) return () => _showDeleteDialog(playlist);
    return () => _showSmartMenu(playlist);
  }

  void _showSmartMenu(PlaylistModel playlist) {
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      builder: (ctx) {
        final c = ctx.colors;
        return SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SheetHandle(),
              SizedBox(height: sp.md),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: z.gutter),
                child: Semantics(
                  header: true,
                  child: Text(
                    playlist.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.titleMedium.copyWith(color: c.text),
                  ),
                ),
              ),
              SizedBox(height: sp.xs),
              if (playlist.editable)
                ListTile(
                  leading: const Icon(Icons.tune_rounded),
                  title: const Text('Edit rules'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _edit(playlist);
                  },
                ),
              ListTile(
                leading: Icon(Icons.delete_rounded, color: c.danger),
                title: Text('Delete', style: TextStyle(color: c.danger)),
                onTap: () {
                  Navigator.pop(ctx);
                  _showDeleteDialog(playlist);
                },
              ),
              SizedBox(height: sp.md),
            ],
          ),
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
      playlistTabProvider(ref.watch(currentServerProvider)),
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
              onRetry: _invalidate,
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
    // Only a server that has smart playlists lists any (the built-in ones are
    // there for everyone), so one that has none cannot make them either.
    final smartAvailable = playlists.any((p) => p.smart);
    final cells = playlists.length + 1; // every playlist, then New playlist
    final rows = (cells + 1) ~/ 2;

    Widget cell(int i) {
      if (i < playlists.length) {
        final playlist = playlists[i];
        return _PlaylistTile(
          playlist: playlist,
          onTap: () => _open(playlist),
          onLongPress: _longPress(playlist),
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
              onAddSmart: smartAvailable ? _edit : null,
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
  const _Header({
    this.count,
    this.onAdd,
    this.onAddSmart,
    this.showBack = false,
  });

  final int? count;
  final VoidCallback? onAdd;

  /// Makes a smart playlist. Null on a server that has none.
  final VoidCallback? onAddSmart;
  final bool showBack;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;
    final n = count;
    final add = onAdd;
    final addSmart = onAddSmart;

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
          if (addSmart != null)
            IconButton(
              tooltip: 'New smart playlist',
              onPressed: addSmart,
              icon: const Icon(Icons.auto_awesome_rounded),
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

  /// Null for a playlist that cannot be changed.
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const r = TempoTokens.radius;
    const sp = TempoTokens.space;
    final c = context.colors;
    final count = countLabel(playlist.trackCount, 'track');
    final smart = playlist.smart;

    return Semantics(
      button: true,
      label: smart
          ? '${playlist.name}, smart playlist, $count'
          : '${playlist.name}, $count',
      onLongPressHint: onLongPress == null
          ? null
          : (smart ? 'Edit or delete playlist' : 'Delete playlist'),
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
              child: Stack(
                fit: StackFit.expand,
                children: [
                  TempoCover(
                    url: null,
                    accent: context.accent.hex,
                    radius: r.cardAll,
                  ),
                  if (smart)
                    Positioned(
                      top: sp.xs,
                      left: sp.xs,
                      child: const SmartBadge(),
                    ),
                ],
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
