import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/api/media_urls.dart';
import 'package:frontend/src/audio/handler.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/models/library.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/views/album_detail.dart';
import 'package:frontend/src/views/artist_detail.dart';
import 'package:frontend/src/widgets/add_to_playlist.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:frontend/src/widgets/cover.dart';
import 'package:frontend/src/widgets/format.dart';
import 'package:frontend/src/widgets/page_header.dart';
import 'package:frontend/src/widgets/section_header.dart';
import 'package:frontend/src/widgets/state_view.dart';
import 'package:frontend/src/widgets/state_views.dart';
import 'package:frontend/src/widgets/track_row.dart';
import 'package:frontend/src/widgets/wash.dart';

/// "Good morning", "Good afternoon" or "Good evening" for [now].
String greetingFor(DateTime now) {
  final h = now.hour;
  if (h >= 5 && h < 12) return 'Good morning';
  if (h >= 12 && h < 18) return 'Good afternoon';
  return 'Good evening';
}

class Library extends ConsumerStatefulWidget {
  const Library({super.key});

  @override
  ConsumerState<Library> createState() => _LibraryState();
}

class _LibraryState extends ConsumerState<Library> {
  static const _dailyMixLength = 50;
  static const _shuffleAllLength = 500;

  final _emptyRefresh = GlobalKey<RefreshIndicatorState>();

  AutoDisposeFutureProvider<List<TrackModel>> get _tracks =>
      libraryTracksProvider(ref.read(currentServerProvider));

  Future<void> _refresh() async {
    try {
      final _ = await ref.refresh(_tracks.future);
    } catch (e) {
      if (mounted) showErrorSnackBar(context, e);
    }
  }

  Future<void> _loadMix(TempoAudioHandler handler, int count) async {
    try {
      final tracks = await ref
          .read(libraryRepositoryProvider)
          .shuffledTracks(limit: count);
      if (tracks.isNotEmpty) await handler.loadQueue(tracks, 0);
    } catch (e) {
      if (mounted) showErrorSnackBar(context, e);
    }
  }

  void _play(TempoAudioHandler handler, List<TrackModel> tracks, int index) {
    const window = 25;
    final start = (index - window).clamp(0, tracks.length);
    final end = (index + window + 1).clamp(0, tracks.length);
    handler.loadQueue(tracks.sublist(start, end), index - start);
  }

  @override
  Widget build(BuildContext context) {
    final handler = ref.read(audioHandlerProvider);
    final thumbnails = ref.watch(mediaUrlsProvider);
    final c = context.colors;

    return Scaffold(
      body: asyncView(
        ref.watch(libraryTracksProvider(ref.watch(currentServerProvider))),
        error: (error) => SafeArea(
          child: ErrorView(
            title: 'Could not load library',
            error: error,
            onRetry: () => ref.invalidate(_tracks),
          ),
        ),
        data: (tracks) {
          if (tracks.isEmpty) {
            return SafeArea(
              child: RefreshIndicator(
                key: _emptyRefresh,
                color: context.accent.color,
                backgroundColor: c.surface2,
                onRefresh: _refresh,
                child: TempoStateView(
                  icon: Icons.library_music_rounded,
                  title: 'Your library is empty',
                  body: 'Add music on the server, then pull down to refresh.',
                  actions: [
                    PillButton(
                      label: 'Refresh',
                      onPressed: () => _emptyRefresh.currentState?.show(),
                    ),
                  ],
                ),
              ),
            );
          }

          return AccentWash.header(
            height: TempoTokens.size.washHeight,
            strength: TempoTokens.wash.soft,
            child: RefreshIndicator(
              color: context.accent.color,
              backgroundColor: c.surface2,
              onRefresh: _refresh,
              child: CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(child: _Heading(handler: handler)),
                  SliverToBoxAdapter(
                    child: _Hero(
                      handler: handler,
                      mixLength: _dailyMixLength,
                      onStartMix: () => _loadMix(handler, _dailyMixLength),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: _Mixes(
                      onDaily: () => _loadMix(handler, _dailyMixLength),
                      onDiscovery: () => _loadMix(handler, 30),
                      onLongPlay: () => _loadMix(handler, 100),
                    ),
                  ),
                  const SliverToBoxAdapter(child: _BrowseTiles()),
                  SliverToBoxAdapter(
                    child: _SongsHeader(
                      count: tracks.length,
                      onShuffle: () => _loadMix(handler, _shuffleAllLength),
                    ),
                  ),
                  SliverSafeArea(
                    top: false,
                    sliver: _SongList(
                      tracks: tracks,
                      handler: handler,
                      thumbnails: thumbnails,
                      onPlay: (i) => _play(handler, tracks, i),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: SizedBox(height: TempoTokens.space.xxl),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The greeting and the big "Library" title.
class _Heading extends StatelessWidget {
  const _Heading({required this.handler});

  final TempoAudioHandler handler;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    final c = context.colors;
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: EdgeInsets.only(
          left: TempoTokens.size.gutter,
          top: TempoTokens.space.sm,
          right: TempoTokens.size.gutter,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              greetingFor(DateTime.now()),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.body.copyWith(color: c.textSecondary),
            ),
            Semantics(
              header: true,
              child: Text(
                'Library',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.displayLarge.copyWith(color: c.text),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A big card on the cover of what is playing, with a play button; before
/// anything has played, an accent card that starts a shuffled mix.
class _Hero extends StatelessWidget {
  const _Hero({
    required this.handler,
    required this.mixLength,
    required this.onStartMix,
  });

  final TempoAudioHandler handler;
  final int mixLength;
  final VoidCallback onStartMix;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;
    final accent = context.accent.color;

    return Padding(
      padding: EdgeInsets.only(
        left: TempoTokens.size.gutter,
        top: sp.md,
        right: TempoTokens.size.gutter,
      ),
      child: StreamBuilder<MediaItem?>(
        stream: handler.mediaItem,
        initialData: handler.mediaItem.valueOrNull,
        builder: (context, snap) {
          final item = snap.data;
          final playing = item != null;
          return ClipRRect(
            key: const Key('library-hero'),
            borderRadius: TempoTokens.radius.heroAll,
            child: Stack(
              children: [
                Positioned.fill(
                  child: playing
                      ? TempoCover(
                          url: item.artUri?.toString(),
                          accent: readAccentField(item.extras?['accent']),
                          radius: BorderRadius.zero,
                        )
                      : DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                Color.alphaBlend(
                                  accent.withValues(
                                    alpha: TempoTokens.wash.strong,
                                  ),
                                  c.surface1,
                                ),
                                Color.alphaBlend(
                                  accent.withValues(
                                    alpha: TempoTokens.wash.soft,
                                  ),
                                  c.surface1,
                                ),
                              ],
                            ),
                          ),
                        ),
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [c.scrim, Colors.transparent],
                      ),
                    ),
                  ),
                ),
                Container(
                  constraints: BoxConstraints(
                    minHeight: TempoTokens.size.heroCardHeight,
                  ),
                  alignment: AlignmentDirectional.bottomStart,
                  padding: EdgeInsetsDirectional.fromSTEB(
                    sp.md + sp.xxs,
                    sp.md,
                    TempoTokens.size.fab + sp.lg + sp.md,
                    sp.md + sp.xxs,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        (playing ? 'Continue listening' : 'Start listening')
                            .toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.label.copyWith(color: c.onWash),
                      ),
                      SizedBox(height: sp.xxs),
                      Text(
                        playing ? item.title : 'Shuffle your library',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.titleMedium.copyWith(color: c.white),
                      ),
                      Text(
                        playing
                            ? (item.artist ?? '')
                            : 'A mix of $mixLength tracks',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.bodySmall.copyWith(color: c.onWash),
                      ),
                    ],
                  ),
                ),
                PositionedDirectional(
                  end: sp.md + sp.xxs,
                  bottom: sp.md + sp.xxs,
                  child: playing
                      ? StreamBuilder<PlaybackState>(
                          stream: handler.playbackState,
                          builder: (context, state) {
                            final isPlaying = state.data?.playing ?? false;
                            return PlayFab(
                              light: true,
                              icon: isPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              semanticLabel: isPlaying ? 'Pause' : 'Play',
                              onPressed: isPlaying
                                  ? handler.pause
                                  : handler.play,
                            );
                          },
                        )
                      : PlayFab(
                          light: true,
                          semanticLabel: 'Play a shuffled mix',
                          onPressed: onStartMix,
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Mixes extends StatelessWidget {
  const _Mixes({
    required this.onDaily,
    required this.onDiscovery,
    required this.onLongPlay,
  });

  final VoidCallback onDaily;
  final VoidCallback onDiscovery;
  final VoidCallback onLongPlay;

  @override
  Widget build(BuildContext context) {
    final gap = SizedBox(width: TempoTokens.space.sm);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: "Today's mixes"),
        SizedBox(
          height: TempoTokens.size.cardCover,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: TempoTokens.size.gutter),
            children: [
              _MixCard(
                title: 'Daily Mix',
                subtitle: 'Your favourites shuffled',
                icon: Icons.shuffle_rounded,
                onTap: onDaily,
              ),
              gap,
              _MixCard(
                title: 'Discovery',
                subtitle: 'Random deep cuts',
                icon: Icons.explore_rounded,
                onTap: onDiscovery,
              ),
              gap,
              _MixCard(
                title: 'Long Play',
                subtitle: '100 track marathon',
                icon: Icons.all_inclusive_rounded,
                onTap: onLongPlay,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _MixCard extends StatelessWidget {
  const _MixCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;
    final accent = context.accent.color;
    return Semantics(
      button: true,
      child: Material(
        color: c.surface1,
        borderRadius: TempoTokens.radius.cardAll,
        clipBehavior: Clip.antiAlias,
        child: Ink(
          width: TempoTokens.size.cardCover,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                accent.withValues(alpha: TempoTokens.wash.tintSoft),
                accent.withValues(alpha: TempoTokens.wash.transparent),
              ],
            ),
          ),
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: EdgeInsets.all(sp.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, color: accent, size: TempoTokens.size.iconMedium),
                  const Spacer(),
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.cardTitle.copyWith(color: c.text),
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.caption.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The Artists and Albums doors.
class _BrowseTiles extends StatelessWidget {
  const _BrowseTiles();

  @override
  Widget build(BuildContext context) {
    final gap = SizedBox(width: TempoTokens.space.sm);
    return Padding(
      padding: EdgeInsets.only(
        left: TempoTokens.size.gutter,
        top: TempoTokens.space.lg,
        right: TempoTokens.size.gutter,
      ),
      child: Row(
        children: [
          Expanded(
            child: _BrowseTile(
              label: 'Artists',
              icon: Icons.person_rounded,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const _ArtistBrowser()),
              ),
            ),
          ),
          gap,
          Expanded(
            child: _BrowseTile(
              label: 'Albums',
              icon: Icons.album_rounded,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const AlbumBrowser()),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BrowseTile extends StatelessWidget {
  const _BrowseTile({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      child: Material(
        color: c.surface1,
        borderRadius: TempoTokens.radius.cardAll,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: TempoTokens.size.fieldHeight,
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: TempoTokens.space.md),
              child: Row(
                children: [
                  Icon(icon, color: context.accent.color),
                  SizedBox(width: TempoTokens.space.sm),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TempoTokens.type.titleSmall.copyWith(
                        color: c.text,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SongsHeader extends StatelessWidget {
  const _SongsHeader({required this.count, required this.onShuffle});

  final int count;
  final VoidCallback onShuffle;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    final c = context.colors;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        TempoTokens.size.gutter,
        TempoTokens.space.lg,
        TempoTokens.size.gutter,
        TempoTokens.space.xs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    'All songs',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.titleMedium.copyWith(color: c.text),
                  ),
                ),
                Text(
                  countLabel(count, 'track'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodySmall.copyWith(color: c.textSecondary),
                ),
              ],
            ),
          ),
          SizedBox(width: TempoTokens.space.sm),
          PillButton(
            label: 'Shuffle',
            icon: Icons.shuffle_rounded,
            onPressed: onShuffle,
          ),
        ],
      ),
    );
  }
}

class _SongList extends StatelessWidget {
  const _SongList({
    required this.tracks,
    required this.handler,
    required this.thumbnails,
    required this.onPlay,
  });

  final List<TrackModel> tracks;
  final TempoAudioHandler handler;
  final MediaUrls thumbnails;
  final ValueChanged<int> onPlay;

  @override
  Widget build(BuildContext context) {
    // One listener for the whole list, not one per row.
    return StreamBuilder<MediaItem?>(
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
              coverUrl: thumbnails.thumbnail(track.id).toString(),
              coverAccent: track.accent,
              playing: playingId == track.id.toString(),
              onTap: () => onPlay(index),
              onLongPress: () => showAddToPlaylistDialog(context, track),
            );
          }, childCount: tracks.length),
        );
      },
    );
  }
}

/// The page for a browse list: the header over the error, empty or loading
/// state, or null once there is something to list.
Widget? _browseState<T>(
  AsyncValue<List<T>> value, {
  required String title,
  required String errorTitle,
  required IconData emptyIcon,
  required String emptyTitle,
  required String emptyBody,
  required VoidCallback onRetry,
}) {
  if (value.hasValue && value.requireValue.isNotEmpty) return null;
  return Column(
    children: [
      PageHeader(title: title),
      Expanded(
        child: asyncView(
          value,
          error: (error) =>
              ErrorView(title: errorTitle, error: error, onRetry: onRetry),
          data: (_) => TempoStateView(
            icon: emptyIcon,
            title: emptyTitle,
            body: emptyBody,
          ),
        ),
      ),
    ],
  );
}

class _ArtistBrowser extends ConsumerWidget {
  const _ArtistBrowser();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final artistsOnServer = artistsProvider(ref.watch(currentServerProvider));
    final value = ref.watch(artistsOnServer);
    final artists = value.valueOrNull ?? const <ArtistSummary>[];
    final state = _browseState(
      value,
      title: 'Artists',
      errorTitle: 'Could not load artists',
      emptyIcon: Icons.person_rounded,
      emptyTitle: 'No artists yet',
      emptyBody: 'Artists appear once your music has been scanned.',
      onRetry: () => ref.invalidate(artistsOnServer),
    );

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child:
            state ??
            CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: PageHeader(
                    title: 'Artists',
                    subtitle: countLabel(artists.length, 'artist'),
                  ),
                ),
                SliverToBoxAdapter(
                  child: SizedBox(height: TempoTokens.space.xs),
                ),
                SliverList(
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final a = artists[index];
                    return _ArtistRow(name: a.name, trackCount: a.trackCount);
                  }, childCount: artists.length),
                ),
                SliverToBoxAdapter(
                  child: SizedBox(height: TempoTokens.space.xxl),
                ),
              ],
            ),
      ),
    );
  }
}

class _ArtistRow extends StatelessWidget {
  const _ArtistRow({required this.name, required this.trackCount});

  final String name;
  final int trackCount;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    final c = context.colors;
    return Semantics(
      button: true,
      label: '$name, ${countLabel(trackCount, 'track')}',
      excludeSemantics: true,
      child: InkWell(
        key: Key('artist-row-$name'),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) =>
                ArtistDetailView(artist: name, trackCount: trackCount),
          ),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: TempoTokens.size.rowHeight),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: TempoTokens.size.gutter,
              vertical: TempoTokens.space.xs,
            ),
            child: Row(
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: c.surface2,
                    shape: BoxShape.circle,
                  ),
                  child: SizedBox.square(
                    dimension: TempoTokens.size.rowCover,
                    child: Icon(Icons.person_rounded, color: c.textSecondary),
                  ),
                ),
                SizedBox(width: TempoTokens.space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.titleSmall.copyWith(color: c.text),
                      ),
                      Text(
                        countLabel(trackCount, 'track'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.bodySmall.copyWith(color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: c.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class AlbumBrowser extends ConsumerWidget {
  const AlbumBrowser({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albumsOnServer = albumsProvider(ref.watch(currentServerProvider));
    final value = ref.watch(albumsOnServer);
    final albums = value.valueOrNull ?? const <AlbumSummary>[];
    final thumbnails = ref.watch(mediaUrlsProvider);
    final state = _browseState(
      value,
      title: 'Albums',
      errorTitle: 'Could not load albums',
      emptyIcon: Icons.album_rounded,
      emptyTitle: 'No albums yet',
      emptyBody: 'Albums appear once your music has been scanned.',
      onRetry: () => ref.invalidate(albumsOnServer),
    );
    final rows = (albums.length + 1) ~/ 2;

    Widget tile(AlbumSummary album) =>
        _AlbumTile(album: album, thumbnails: thumbnails);

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child:
            state ??
            CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: PageHeader(
                    title: 'Albums',
                    subtitle: countLabel(albums.length, 'album'),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.all(TempoTokens.size.gutter),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate((context, row) {
                      final i = row * 2;
                      return Padding(
                        padding: EdgeInsets.only(
                          bottom: TempoTokens.space.lg - TempoTokens.space.xxs,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: tile(albums[i])),
                            SizedBox(width: TempoTokens.space.sm),
                            Expanded(
                              child: i + 1 < albums.length
                                  ? tile(albums[i + 1])
                                  : const SizedBox.shrink(),
                            ),
                          ],
                        ),
                      );
                    }, childCount: rows),
                  ),
                ),
                SliverToBoxAdapter(
                  child: SizedBox(height: TempoTokens.space.xxl),
                ),
              ],
            ),
      ),
    );
  }
}

class _AlbumTile extends StatelessWidget {
  const _AlbumTile({required this.album, required this.thumbnails});

  final AlbumSummary album;
  final MediaUrls thumbnails;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    final c = context.colors;
    final name = album.title;
    final artist = album.artist;
    final id = album.firstTrackId;
    return Semantics(
      button: true,
      label: '$name, $artist',
      excludeSemantics: true,
      child: GestureDetector(
        key: Key('album-tile-$id'),
        behavior: HitTestBehavior.opaque,
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => AlbumDetailView(album: name, artist: artist),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: TempoTokens.radius.cardAll,
                boxShadow: TempoTokens.shadow.cover,
              ),
              child: AspectRatio(
                aspectRatio: 1,
                child: TempoCover(
                  url: id == null ? null : thumbnails.thumbnail(id).toString(),
                  accent: album.accent,
                  radius: TempoTokens.radius.cardAll,
                ),
              ),
            ),
            SizedBox(height: TempoTokens.space.sm),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.cardTitle.copyWith(color: c.text),
            ),
            Text(
              artist,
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
