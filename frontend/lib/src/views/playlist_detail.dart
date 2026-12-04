import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/api/api_exception.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/models/playlist.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:frontend/src/widgets/cover.dart';
import 'package:frontend/src/widgets/format.dart';
import 'package:frontend/src/widgets/page_header.dart';
import 'package:frontend/src/widgets/state_view.dart';
import 'package:frontend/src/widgets/state_views.dart';
import 'package:frontend/src/widgets/track_row.dart';
import 'package:frontend/src/widgets/wash.dart';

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
    final loadMoreError = _loadMoreError;

    if (_loading || _error != null || _tracks.isEmpty) {
      return Scaffold(body: _stateBody(context));
    }

    const sp = TempoTokens.space;
    const z = TempoTokens.size;
    return Scaffold(
      body: CustomScrollView(
        controller: _scrollController,
        slivers: [
          SliverToBoxAdapter(
            child: _Hero(
              playlist: widget.playlist,
              coverUrls: [
                for (final track in _tracks.take(4))
                  thumbnails.thumbnail(track.id).toString(),
              ],
              count: _count,
              onPlay: _playing ? null : () => _play(0),
            ),
          ),
          StreamBuilder<MediaItem?>(
            stream: handler.mediaItem,
            initialData: handler.mediaItem.valueOrNull,
            builder: (context, snap) {
              final currentId = snap.data?.id;
              return SliverList(
                delegate: SliverChildBuilderDelegate((context, index) {
                  if (index >= _tracks.length) {
                    if (loadMoreError != null) {
                      return _LoadMoreError(
                        error: loadMoreError,
                        onRetry: _loadMore,
                      );
                    }
                    return Padding(
                      padding: EdgeInsets.symmetric(vertical: sp.lg),
                      child: const Center(child: CircularProgressIndicator()),
                    );
                  }
                  final track = _tracks[index];
                  return Dismissible(
                    key: ValueKey('playlist_${track.id}'),
                    direction: DismissDirection.endToStart,
                    background: Container(
                      alignment: Alignment.centerRight,
                      padding: EdgeInsets.only(right: z.gutter),
                      color: context.colors.danger,
                      child: Icon(
                        Icons.delete_rounded,
                        color: context.colors.onAccentDark,
                      ),
                    ),
                    confirmDismiss: (_) => _remove(track),
                    child: TrackRow(
                      title: track.title,
                      subtitle: track.artist,
                      coverUrl: thumbnails.thumbnail(track.id).toString(),
                      coverAccent: track.accent,
                      playing: currentId == track.id.toString(),
                      onTap: () => _play(index),
                    ),
                  );
                }, childCount: _tracks.length + (_hasMore ? 1 : 0)),
              );
            },
          ),
          SliverToBoxAdapter(child: SizedBox(height: sp.lg)),
        ],
      ),
    );
  }

  /// Loading, error and empty: the name under the back button, over the
  /// accent wash, with the message filling the rest of the screen.
  Widget _stateBody(BuildContext context) {
    final error = _error;
    final Widget content;
    if (_loading) {
      content = const Center(
        child: CircularProgressIndicator(semanticsLabel: 'Loading tracks'),
      );
    } else if (error != null) {
      content = ErrorView(
        title: "Can't load this playlist",
        error: error,
        onRetry: _retry,
      );
    } else {
      content = const TempoStateView(
        icon: Icons.queue_music_rounded,
        title: 'No tracks yet',
        body: 'Songs you add to this playlist will show up here.',
      );
    }

    return AccentWash.header(
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            PageHeader(
              title: widget.playlist.name,
              onBack: () => Navigator.pop(context),
            ),
            Expanded(child: content),
          ],
        ),
      ),
    );
  }
}

/// The top of a loaded playlist: back button, a 2 by 2 mosaic of the first
/// four covers, the name and count, and the play button. The accent wash is
/// drawn behind it and scrolls away with it.
class _Hero extends StatelessWidget {
  const _Hero({
    required this.playlist,
    required this.coverUrls,
    required this.count,
    required this.onPlay,
  });

  final PlaylistModel playlist;

  /// Thumbnails of the first four tracks, for the mosaic.
  final List<String> coverUrls;
  final int count;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const r = TempoTokens.radius;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final c = context.colors;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Fixed height, so it fades out below the header, behind the rows.
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: z.washHeight,
          child: AccentWash.header(child: const SizedBox.shrink()),
        ),
        SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: z.appBarHeight,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: sp.xs),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: 'Back',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.arrow_back_rounded),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(height: sp.xs),
              Center(
                child: DecoratedBox(
                  key: const Key('playlist-mosaic-frame'),
                  decoration: BoxDecoration(
                    borderRadius: r.heroAll,
                    boxShadow: TempoTokens.shadow.coverLarge,
                  ),
                  child: TempoMosaic(
                    urls: coverUrls,
                    size: z.mosaicLarge,
                    radius: r.heroAll,
                  ),
                ),
              ),
              SizedBox(height: sp.md),
              Padding(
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
                              playlist.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: t.titleLarge.copyWith(color: c.text),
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
                    SizedBox(width: sp.sm),
                    PlayFab(onPressed: onPlay, semanticLabel: 'Play all'),
                  ],
                ),
              ),
              SizedBox(height: sp.xs),
            ],
          ),
        ),
      ],
    );
  }
}

/// Shown in place of the next page when it failed to load: the reason and a
/// Retry button.
class _LoadMoreError extends StatelessWidget {
  const _LoadMoreError({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: sp.sm),
      child: Column(
        children: [
          Text(
            describeError(error),
            textAlign: TextAlign.center,
            style: TempoTokens.type.bodySmall.copyWith(
              color: context.colors.textSecondary,
            ),
          ),
          SizedBox(height: sp.xs),
          PillButton(label: 'Retry', primary: false, onPressed: onRetry),
        ],
      ),
    );
  }
}
