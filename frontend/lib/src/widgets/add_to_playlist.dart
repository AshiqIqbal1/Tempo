import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/playlist.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/format.dart';
import 'package:tempo/src/widgets/sheet_handle.dart';
import 'package:tempo/src/widgets/state_views.dart';

Future<void> showAddToPlaylistDialog(
  BuildContext context,
  TrackModel track,
) async {
  final repository = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(playlistRepositoryProvider);
  final List<PlaylistModel> playlists;
  try {
    playlists = await repository.playlists();
  } catch (e) {
    if (context.mounted) {
      showErrorSnackBar(context, e, prefix: 'Could not load playlists');
    }
    return;
  }

  if (!context.mounted) return;

  // Colour, shape and corner radius come from the bottom sheet theme.
  showModalBottomSheet(
    context: context,
    useRootNavigator: true,
    builder: (ctx) => SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SheetHeader(title: track.title),
          if (playlists.isEmpty)
            const _NoPlaylists()
          else
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.only(bottom: TempoTokens.space.md),
                children: [
                  for (final p in playlists)
                    _PlaylistRow(
                      playlist: p,
                      onTap: () async {
                        Object? failure;
                        try {
                          await repository.addTrack(p.id, track.id);
                        } catch (e) {
                          failure = e;
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (!context.mounted) return;
                        if (failure != null) {
                          showErrorSnackBar(
                            context,
                            failure,
                            prefix: 'Could not add to ${p.name}',
                          );
                          return;
                        }
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Added to ${p.name}')),
                        );
                      },
                    ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}

/// The drag handle, "Add to playlist" and the song being added.
class _SheetHeader extends StatelessWidget {
  const _SheetHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final c = context.colors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SheetHandle(),
        SizedBox(height: sp.md),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: z.gutter),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'Add to playlist',
                  style: t.titleMedium.copyWith(color: c.text),
                ),
              ),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.bodySmall.copyWith(color: c.textSecondary),
              ),
            ],
          ),
        ),
        SizedBox(height: sp.sm),
      ],
    );
  }
}

/// What the sheet shows when there is nowhere to add the song yet.
class _NoPlaylists extends StatelessWidget {
  const _NoPlaylists();

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        TempoTokens.size.gutter,
        sp.sm,
        TempoTokens.size.gutter,
        sp.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('No playlists yet', style: t.titleSmall.copyWith(color: c.text)),
          SizedBox(height: sp.xxs),
          Text(
            'Create one in the Playlists tab, then add songs here.',
            style: t.body.copyWith(color: c.textSecondary),
          ),
        ],
      ),
    );
  }
}

/// One playlist: an icon tile (a playlist has no cover), its name and count.
class _PlaylistRow extends StatelessWidget {
  const _PlaylistRow({required this.playlist, required this.onTap});

  final PlaylistModel playlist;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final c = context.colors;
    final accent = context.accent.color;
    final count = countLabel(playlist.trackCount, 'track');

    return Semantics(
      button: true,
      label: '${playlist.name}, $count',
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        key: Key('add-row-${playlist.id}'),
        onTap: onTap,
        excludeFromSemantics: true,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: z.rowHeight),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: z.gutter),
            child: Row(
              children: [
                DecoratedBox(
                  key: Key('add-row-icon-${playlist.id}'),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: TempoTokens.wash.tintTile),
                    borderRadius: TempoTokens.radius.thumbAll,
                  ),
                  child: SizedBox.square(
                    dimension: z.rowCover,
                    child: Icon(Icons.queue_music_rounded, color: accent),
                  ),
                ),
                SizedBox(width: sp.sm),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        playlist.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.titleSmall.copyWith(color: c.text),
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
              ],
            ),
          ),
        ),
      ),
    );
  }
}
