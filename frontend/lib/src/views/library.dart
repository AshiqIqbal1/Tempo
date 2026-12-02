import 'package:audio_service/audio_service.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/audio/handler.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/models/library.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/views/album_detail.dart';
import 'package:frontend/src/views/artist_detail.dart';
import 'package:frontend/src/widgets/add_to_playlist.dart';
import 'package:frontend/src/widgets/state_views.dart';

const _emptyLibraryMessage =
    'No music yet. Add files to your music folder and run a scan.';

class Library extends ConsumerStatefulWidget {
  const Library({super.key});

  @override
  ConsumerState<Library> createState() => _LibraryState();
}

class _LibraryState extends ConsumerState<Library> {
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

  Future<void> _shuffleAll(
    TempoAudioHandler handler,
    List<TrackModel> loaded,
  ) async {
    try {
      final shuffled = await ref
          .read(libraryRepositoryProvider)
          .shuffledTracks(limit: 500);
      if (shuffled.isNotEmpty) await handler.loadQueue(shuffled, 0);
    } catch (_) {
      // Offline: shuffle what is already on screen.
      await handler.loadQueue(loaded, 0);
      handler.toggleShuffle();
    }
  }

  Widget _appBar() => SliverAppBar(
    backgroundColor: const Color(0xFF0A0A0A),
    surfaceTintColor: Colors.transparent,
    pinned: true,
    expandedHeight: 100,
    flexibleSpace: FlexibleSpaceBar(
      titlePadding: const EdgeInsets.only(left: 20, bottom: 16),
      title: const Text(
        'Library',
        style: TextStyle(
          color: Colors.white,
          fontSize: 28,
          fontWeight: FontWeight.w800,
        ),
      ),
      background: const ColoredBox(color: Color(0xFF0A0A0A)),
    ),
  );

  Widget _empty() => RefreshIndicator(
    key: _emptyRefresh,
    color: Colors.white,
    backgroundColor: const Color(0xFF1A1A1A),
    onRefresh: _refresh,
    child: CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        _appBar(),
        SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyView(
            icon: Icons.library_music_outlined,
            message: _emptyLibraryMessage,
            actionLabel: 'Refresh',
            onAction: () => _emptyRefresh.currentState?.show(),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final handler = ref.read(audioHandlerProvider);
    final thumbnails = ref.watch(mediaUrlsProvider);

    return Scaffold(
      body: asyncView(
        ref.watch(libraryTracksProvider(ref.watch(currentServerProvider))),
        error: (error) => ErrorView(
          title: 'Could not load library',
          error: error,
          onRetry: () => ref.invalidate(_tracks),
        ),
        data: (tracks) {
          if (tracks.isEmpty) return _empty();

          return RefreshIndicator(
            color: Colors.white,
            backgroundColor: const Color(0xFF1A1A1A),
            onRefresh: _refresh,
            child: CustomScrollView(
              slivers: [
                _appBar(),
                // Today's Mixes
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.fromLTRB(20, 8, 20, 12),
                        child: Text(
                          'Today\'s Mixes',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 130,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          clipBehavior: Clip.none,
                          children: [
                            _MixCard(
                              title: 'Daily Mix',
                              subtitle: 'Your favourites shuffled',
                              color: const Color(0xFF1DB954),
                              icon: Icons.shuffle,
                              onTap: () => _loadMix(handler, 50),
                            ),
                            const SizedBox(width: 12),
                            _MixCard(
                              title: 'Discovery',
                              subtitle: 'Random deep cuts',
                              color: const Color(0xFF7B68EE),
                              icon: Icons.explore,
                              onTap: () => _loadMix(handler, 30),
                            ),
                            const SizedBox(width: 12),
                            _MixCard(
                              title: 'Long Play',
                              subtitle: '100 track marathon',
                              color: const Color(0xFFE91E63),
                              icon: Icons.all_inclusive,
                              onTap: () => _loadMix(handler, 100),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
                // Browse by Artist/Album
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: GestureDetector(
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const _ArtistBrowser(),
                              ),
                            ),
                            child: Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.06),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.person,
                                    color: Colors.white.withValues(alpha: 0.6),
                                    size: 22,
                                  ),
                                  const SizedBox(width: 10),
                                  const Text(
                                    'Artists',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: GestureDetector(
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const AlbumBrowser(),
                              ),
                            ),
                            child: Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.06),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.album,
                                    color: Colors.white.withValues(alpha: 0.6),
                                    size: 22,
                                  ),
                                  const SizedBox(width: 10),
                                  const Text(
                                    'Albums',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 16, 8),
                    child: Row(
                      children: [
                        Text(
                          '${tracks.length} tracks',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.4),
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const Spacer(),
                        if (tracks.isNotEmpty)
                          TextButton.icon(
                            onPressed: () => _shuffleAll(handler, tracks),
                            icon: const Icon(Icons.shuffle, size: 18),
                            label: const Text('Shuffle'),
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.white.withValues(
                                alpha: 0.7,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                SliverList(
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final track = tracks[index];
                    return _TrackTile(
                      track: track,
                      index: index,
                      handler: handler,
                      thumbnailUrl: thumbnails.thumbnail(track.id).toString(),
                      onTap: () {
                        const window = 25;
                        final start = (index - window).clamp(0, tracks.length);
                        final end = (index + window + 1).clamp(
                          0,
                          tracks.length,
                        );
                        handler.loadQueue(
                          tracks.sublist(start, end),
                          index - start,
                        );
                      },
                    );
                  }, childCount: tracks.length),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 96)),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _TrackTile extends StatelessWidget {
  final TrackModel track;
  final int index;
  final TempoAudioHandler handler;
  final String thumbnailUrl;
  final VoidCallback onTap;
  const _TrackTile({
    required this.track,
    required this.index,
    required this.handler,
    required this.thumbnailUrl,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<MediaItem?>(
      stream: handler.mediaItem,
      builder: (context, snap) {
        final isPlaying = snap.data?.id == track.id.toString();
        return InkWell(
          onTap: onTap,
          onLongPress: () => showAddToPlaylistDialog(context, track),
          splashColor: Colors.white.withValues(alpha: 0.05),
          highlightColor: Colors.white.withValues(alpha: 0.03),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                SizedBox(
                  width: 32,
                  child: isPlaying
                      ? const Icon(
                          Icons.equalizer_rounded,
                          color: Colors.greenAccent,
                          size: 18,
                        )
                      : Text(
                          '${index + 1}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.25),
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                ),
                const SizedBox(width: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    width: 52,
                    height: 52,
                    child: CachedNetworkImage(
                      imageUrl: thumbnailUrl,
                      fit: BoxFit.cover,
                      memCacheWidth: 256,
                      memCacheHeight: 256,
                      placeholder: (_, _) => Container(
                        color: Colors.white.withValues(alpha: 0.05),
                      ),
                      errorWidget: (_, _, _) => Container(
                        color: Colors.white.withValues(alpha: 0.05),
                        child: const Icon(
                          Icons.music_note,
                          color: Colors.white24,
                          size: 24,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track.title,
                        maxLines: 1,
                        style: TextStyle(
                          color: isPlaying ? Colors.greenAccent : Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        track.artist,
                        maxLines: 1,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.5),
                          fontSize: 13,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _MixCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final Color color;
  final IconData icon;
  final VoidCallback onTap;

  const _MixCard({
    required this.title,
    required this.subtitle,
    required this.color,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 160,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              color.withValues(alpha: 0.4),
              color.withValues(alpha: 0.15),
            ],
          ),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.2), width: 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color, size: 28),
            const Spacer(),
            Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              maxLines: 1,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.5),
                fontSize: 11,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Loading, error and empty slivers for the browse pages, or null once
/// there is something to list.
Widget? _browseState<T>(
  AsyncValue<List<T>> value, {
  required String errorTitle,
  required String emptyMessage,
  required IconData emptyIcon,
  required VoidCallback onRetry,
}) {
  if (value.hasValue && value.requireValue.isNotEmpty) return null;
  return SliverFillRemaining(
    hasScrollBody: false,
    child: asyncView(
      value,
      error: (error) =>
          ErrorView(title: errorTitle, error: error, onRetry: onRetry),
      data: (_) => EmptyView(icon: emptyIcon, message: emptyMessage),
    ),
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
      errorTitle: 'Could not load artists',
      emptyMessage: 'No artists yet',
      emptyIcon: Icons.person_outline,
      onRetry: () => ref.invalidate(artistsOnServer),
    );

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            backgroundColor: const Color(0xFF0A0A0A),
            surfaceTintColor: Colors.transparent,
            pinned: true,
            expandedHeight: 100,
            leading: IconButton(
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              onPressed: () => Navigator.pop(context),
            ),
            flexibleSpace: FlexibleSpaceBar(
              titlePadding: const EdgeInsets.only(left: 56, bottom: 16),
              title: const Text(
                'Artists',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                ),
              ),
              background: const ColoredBox(color: Color(0xFF0A0A0A)),
            ),
          ),
          if (state != null)
            state
          else
            SliverList(
              delegate: SliverChildBuilderDelegate((context, index) {
                final a = artists[index];
                return ListTile(
                  leading: CircleAvatar(
                    backgroundColor: Colors.white.withValues(alpha: 0.08),
                    child: const Icon(
                      Icons.person,
                      color: Colors.white54,
                      size: 20,
                    ),
                  ),
                  title: Text(
                    a.name,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    '${a.trackCount} tracks',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.4),
                      fontSize: 12,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right,
                    color: Colors.white.withValues(alpha: 0.3),
                  ),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ArtistDetailView(
                        artist: a.name,
                        trackCount: a.trackCount,
                      ),
                    ),
                  ),
                );
              }, childCount: artists.length),
            ),
        ],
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
      errorTitle: 'Could not load albums',
      emptyMessage: 'No albums yet',
      emptyIcon: Icons.album_outlined,
      onRetry: () => ref.invalidate(albumsOnServer),
    );

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            backgroundColor: const Color(0xFF0A0A0A),
            surfaceTintColor: Colors.transparent,
            pinned: true,
            expandedHeight: 100,
            leading: IconButton(
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              onPressed: () => Navigator.pop(context),
            ),
            flexibleSpace: FlexibleSpaceBar(
              titlePadding: const EdgeInsets.only(left: 56, bottom: 16),
              title: const Text(
                'Albums',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                ),
              ),
              background: const ColoredBox(color: Color(0xFF0A0A0A)),
            ),
          ),
          if (state != null)
            state
          else
            SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  childAspectRatio: 0.85,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                ),
                delegate: SliverChildBuilderDelegate((context, index) {
                  final a = albums[index];
                  final artTrack = a.firstTrackId;
                  return GestureDetector(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) =>
                            AlbumDetailView(album: a.title, artist: a.artist),
                      ),
                    ),
                    child: Container(
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: CachedNetworkImage(
                                imageUrl: artTrack == null
                                    ? ''
                                    : thumbnails.thumbnail(artTrack).toString(),
                                fit: BoxFit.cover,
                                memCacheWidth: 256,
                                memCacheHeight: 256,
                                errorWidget: (_, _, _) => Container(
                                  color: Colors.white.withValues(alpha: 0.05),
                                  child: const Center(
                                    child: Icon(
                                      Icons.album,
                                      color: Colors.white24,
                                      size: 40,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            a.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            a.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.4),
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }, childCount: albums.length),
              ),
            ),
        ],
      ),
    );
  }
}
