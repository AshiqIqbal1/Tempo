import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/api/media_urls.dart';
import 'package:frontend/src/audio/handler.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/accent_scope.dart';
import 'package:frontend/src/widgets/add_to_playlist.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:frontend/src/widgets/cover.dart';
import 'package:frontend/src/widgets/format.dart';
import 'package:frontend/src/widgets/page_header.dart';
import 'package:frontend/src/widgets/state_view.dart';
import 'package:frontend/src/widgets/state_views.dart';
import 'package:frontend/src/widgets/track_row.dart';
import 'package:frontend/src/widgets/wash.dart';

class AlbumDetailView extends ConsumerStatefulWidget {
  final String album;
  final String artist;
  const AlbumDetailView({super.key, required this.album, required this.artist});

  @override
  ConsumerState<AlbumDetailView> createState() => _AlbumDetailViewState();
}

class _AlbumDetailViewState extends ConsumerState<AlbumDetailView> {
  /// The page takes the colour of the album's first cover that has one.
  static String? _accentHexOf(List<TrackModel> tracks) {
    for (final t in tracks) {
      if (t.accent != null) return t.accent;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final handler = ref.read(audioHandlerProvider);
    final thumbnails = ref.watch(mediaUrlsProvider);
    final tracksOnServer = albumTracksProvider((
      server: ref.watch(currentServerProvider),
      album: widget.album,
      artist: widget.artist,
    ));
    final value = ref.watch(tracksOnServer);
    final tracks = value.valueOrNull ?? const <TrackModel>[];

    final Widget body;
    if (tracks.isEmpty) {
      body = Column(
        children: [
          PageHeader(
            title: widget.album,
            onBack: () => Navigator.maybePop(context),
          ),
          Expanded(
            child: asyncView(
              value,
              error: (error) => ErrorView(
                title: 'Could not load tracks',
                error: error,
                onRetry: () => ref.invalidate(tracksOnServer),
              ),
              data: (_) => const TempoStateView(
                icon: Icons.album_rounded,
                title: 'No songs yet',
                body: 'This album has nothing in your library.',
              ),
            ),
          ),
        ],
      );
    } else {
      body = _content(handler, thumbnails, tracks);
    }

    return AccentScope(
      accent: watchAccentResolver(ref)(_accentHexOf(tracks)),
      child: Scaffold(body: SafeArea(bottom: false, child: body)),
    );
  }

  Widget _content(
    TempoAudioHandler handler,
    MediaUrls thumbnails,
    List<TrackModel> tracks,
  ) {
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final c = context.colors;
    final first = tracks.first;

    return AccentWash.header(
      height: z.washHeight,
      strength: TempoTokens.wash.medium,
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: sp.xs),
                child: IconButton(
                  tooltip: 'Back',
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Center(
              child: DecoratedBox(
                key: const Key('album-cover'),
                decoration: BoxDecoration(
                  borderRadius: TempoTokens.radius.heroAll,
                  boxShadow: TempoTokens.shadow.coverLarge,
                ),
                child: TempoCover(
                  url: thumbnails.art(first.id).toString(),
                  accent: first.accent,
                  size: z.mosaicLarge,
                  radius: TempoTokens.radius.heroAll,
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(child: SizedBox(height: sp.md)),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: z.gutter),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            widget.album,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: t.titleLarge.copyWith(color: c.text),
                          ),
                        ),
                        Text(
                          '${widget.artist} · '
                          '${countLabel(tracks.length, 'song')}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.bodySmall.copyWith(color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(width: sp.sm),
                  PlayFab(
                    semanticLabel: 'Play all',
                    onPressed: () => handler.loadQueue(tracks, 0),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(child: SizedBox(height: sp.xs)),
          StreamBuilder<MediaItem?>(
            stream: handler.mediaItem,
            initialData: handler.mediaItem.valueOrNull,
            builder: (context, snap) {
              final playingId = snap.data?.id;
              return SliverList(
                delegate: SliverChildBuilderDelegate((context, index) {
                  final track = tracks[index];
                  return TrackRow(
                    key: ValueKey(track.id),
                    title: track.title,
                    subtitle: track.artist,
                    number: index + 1,
                    playing: playingId == track.id.toString(),
                    onTap: () => handler.loadQueue(tracks, index),
                    onLongPress: () => showAddToPlaylistDialog(context, track),
                  );
                }, childCount: tracks.length),
              );
            },
          ),
          SliverToBoxAdapter(child: SizedBox(height: sp.xxl)),
        ],
      ),
    );
  }
}
