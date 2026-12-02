import 'package:audio_service/audio_service.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/api/api_exception.dart';
import 'package:frontend/src/audio/handler.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/models/playlist.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/widgets/state_views.dart';

class PlaylistDetailView extends ConsumerStatefulWidget {
  final PlaylistModel playlist;
  const PlaylistDetailView({super.key, required this.playlist});

  @override
  ConsumerState<PlaylistDetailView> createState() => _PlaylistDetailViewState();
}

class _PlaylistDetailViewState extends ConsumerState<PlaylistDetailView> {
  static const _pageSize = 20;
  static const _allPageSize = 500;
  final List<TrackModel> _tracks = [];
  int _offset = 0;
  bool _hasMore = true;
  bool _loading = true;
  bool _isLoadingMore = false;
  bool _playing = false;
  late int _count = widget.playlist.trackCount;
  Object? _error;
  Object? _loadMoreError;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _fetchTracks();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_hasMore || _isLoadingMore || _loadMoreError != null) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 300) {
      _loadMore();
    }
  }

  Future<List<TrackModel>> _page(int offset, {int limit = _pageSize}) => ref
      .read(playlistRepositoryProvider)
      .tracks(widget.playlist.id, limit: limit, offset: offset);

  void _retry() {
    setState(() {
      _loading = true;
      _error = null;
    });
    _fetchTracks();
  }

  Future<void> _fetchTracks() async {
    try {
      final tracks = await _page(0);
      if (!mounted) return;
      setState(() {
        _tracks
          ..clear()
          ..addAll(tracks);
        _offset = tracks.length;
        _hasMore = tracks.length == _pageSize;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  /// Fetches every page that is not loaded yet, so a queue holds the whole
  /// playlist rather than only what has been scrolled into view.
  Future<bool> _loadAll() async {
    while (_hasMore) {
      if (_isLoadingMore) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (!mounted) return false;
        continue;
      }
      await _loadMore(limit: _allPageSize);
      if (!mounted) return false;
      if (_loadMoreError != null) return false;
    }
    return true;
  }

  /// Queues the whole playlist starting at [index]. Repeated taps while a
  /// previous one is still loading are ignored.
  Future<void> _play(int index) async {
    if (_playing || _tracks.isEmpty) return;
    final handler = ref.read(audioHandlerProvider);
    setState(() => _playing = true);
    try {
      if (!await _loadAll() || !mounted) {
        if (mounted) _showError('Could not load the whole playlist');
        return;
      }
      await handler.loadQueue(List.of(_tracks), index);
    } finally {
      if (mounted) setState(() => _playing = false);
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Removes [track] from the playlist on the server, then from the list.
  /// Returns false (and shows an error) if the server refuses.
  Future<bool> _remove(TrackModel track) async {
    try {
      await ref
          .read(playlistRepositoryProvider)
          .removeTrack(widget.playlist.id, track.id);
    } catch (_) {
      if (mounted) _showError('Could not remove track');
      return false;
    }
    if (!mounted) return true;
    setState(() {
      final removed = _tracks.indexWhere((t) => t.id == track.id);
      if (removed >= 0) {
        _tracks.removeAt(removed);
        if (_offset > 0) _offset--;
      }
      if (_count > 0) _count--;
    });
    return true;
  }

  Future<void> _loadMore({int limit = _pageSize}) async {
    setState(() {
      _isLoadingMore = true;
      _loadMoreError = null;
    });
    try {
      final newTracks = await _page(_offset, limit: limit);
      if (!mounted) return;
      setState(() {
        _tracks.addAll(newTracks);
        _offset += newTracks.length;
        _hasMore = newTracks.length == limit;
        _isLoadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadMoreError = e;
        _isLoadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final handler = ref.read(audioHandlerProvider);
    final thumbnails = ref.watch(mediaUrlsProvider);
    final error = _error;
    final loadMoreError = _loadMoreError;

    return Scaffold(
      body: CustomScrollView(
        controller: _scrollController,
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
              title: Text(
                widget.playlist.name,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
              background: const ColoredBox(color: Color(0xFF0A0A0A)),
            ),
          ),
          if (_loading)
            const SliverFillRemaining(
              child: Center(child: CircularProgressIndicator()),
            )
          else if (error != null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: ErrorView(
                title: 'Could not load playlist',
                error: error,
                onRetry: _retry,
              ),
            )
          else if (_tracks.isEmpty)
            SliverFillRemaining(
              child: Center(
                child: Text(
                  'No tracks in this playlist',
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.4)),
                ),
              ),
            )
          else ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 16, 8),
                child: Row(
                  children: [
                    Text(
                      '$_count tracks',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.4),
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: _playing ? null : () => _play(0),
                      icon: const Icon(Icons.play_arrow, size: 18),
                      label: const Text('Play All'),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white.withValues(alpha: 0.7),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SliverList(
              delegate: SliverChildBuilderDelegate((context, index) {
                if (index >= _tracks.length) {
                  if (loadMoreError != null) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Column(
                        children: [
                          Text(
                            describeError(loadMoreError),
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.4),
                              fontSize: 13,
                            ),
                          ),
                          TextButton(
                            onPressed: _loadMore,
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    );
                  }
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                final track = _tracks[index];
                return Dismissible(
                  key: ValueKey('playlist_${track.id}'),
                  direction: DismissDirection.endToStart,
                  background: Container(
                    alignment: Alignment.centerRight,
                    padding: const EdgeInsets.only(right: 20),
                    color: Colors.red.withValues(alpha: 0.3),
                    child: const Icon(Icons.delete, color: Colors.white),
                  ),
                  confirmDismiss: (_) => _remove(track),
                  child: _PlaylistTrackTile(
                    track: track,
                    index: index,
                    handler: handler,
                    thumbnailUrl: thumbnails.thumbnail(track.id).toString(),
                    onTap: () => _play(index),
                  ),
                );
              }, childCount: _tracks.length + (_hasMore ? 1 : 0)),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 96)),
        ],
      ),
    );
  }
}

class _PlaylistTrackTile extends StatelessWidget {
  final TrackModel track;
  final int index;
  final TempoAudioHandler handler;
  final String thumbnailUrl;
  final VoidCallback onTap;

  const _PlaylistTrackTile({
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
