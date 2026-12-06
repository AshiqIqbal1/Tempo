import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/playlist.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/smart_playlist_editor.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/format.dart';
import 'package:tempo/src/widgets/page_header.dart';
import 'package:tempo/src/widgets/smart_badge.dart';
import 'package:tempo/src/widgets/state_view.dart';
import 'package:tempo/src/widgets/state_views.dart';
import 'package:tempo/src/widgets/track_row.dart';
import 'package:tempo/src/widgets/wash.dart';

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
  late PlaylistModel _playlist = widget.playlist;
  late int _count = _playlist.trackCount;

  /// Where the next page of a smart playlist starts: the `next` the server
  /// gave with the last one. A smart playlist is read live, so it is paged by
  /// this cursor and never by offset.
  String? _cursor;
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

  /// The first page, or the one after what is loaded. [more] is whether
  /// another page follows it.
  Future<({List<TrackModel> tracks, bool more})> _page({
    bool first = false,
    int limit = _pageSize,
  }) async {
    final repository = ref.read(playlistRepositoryProvider);
    if (_playlist.smart) {
      final page = await repository.smartTracks(
        _playlist.id,
        after: first ? null : _cursor,
        limit: limit,
      );
      _cursor = page.next;
      return (tracks: page.tracks, more: page.next != null);
    }
    final tracks = await repository.tracks(
      _playlist.id,
      limit: limit,
      offset: first ? 0 : _offset,
    );
    return (tracks: tracks, more: tracks.length == limit);
  }

  /// Opens the editor on this smart playlist's rules. When they are saved the
  /// name and the tracks are read again.
  Future<void> _edit() async {
    final saved = await Navigator.push<PlaylistModel>(
      context,
      MaterialPageRoute(
        builder: (_) => SmartPlaylistEditor(playlist: _playlist),
      ),
    );
    if (saved == null || !mounted) return;
    setState(() {
      _playlist = saved;
      _count = saved.trackCount;
      _loading = true;
      _error = null;
    });
    await _fetchTracks();
  }

  void _retry() {
    setState(() {
      _loading = true;
      _error = null;
    });
    _fetchTracks();
  }

  Future<void> _fetchTracks() async {
    try {
      final page = await _page(first: true);
      if (!mounted) return;
      setState(() {
        _tracks
          ..clear()
          ..addAll(page.tracks);
        _offset = page.tracks.length;
        _hasMore = page.more;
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
          .removeTrack(_playlist.id, track.id);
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
      final page = await _page(limit: limit);
      if (!mounted) return;
      setState(() {
        _tracks.addAll(page.tracks);
        _offset += page.tracks.length;
        _hasMore = page.more;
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
              playlist: _playlist,
              onEdit: _playlist.editable ? _edit : null,
              coverUrls: [
                for (final track in _tracks.take(4))
                  thumbnails.thumbnailFor(track).toString(),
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
                  final row = TrackRow(
                    title: track.title,
                    subtitle: track.artist,
                    coverUrl: thumbnails.thumbnailFor(track).toString(),
                    coverAccent: track.accent,
                    playing: currentId == track.id.toString(),
                    onTap: () => _play(index),
                  );
                  // The tracks of a smart playlist come from its rules, so
                  // there is nothing to remove by hand.
                  if (_playlist.smart) return row;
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
                    child: row,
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
    } else if (_playlist.smart) {
      content = const TempoStateView(
        icon: Icons.auto_awesome_rounded,
        title: 'No tracks match yet',
        body: 'Tracks that match the rules will show up here.',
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
              title: _playlist.name,
              onBack: () => Navigator.pop(context),
              actions: [
                if (_playlist.editable && !_loading)
                  IconButton(
                    tooltip: 'Edit rules',
                    onPressed: _edit,
                    icon: const Icon(Icons.tune_rounded),
                  ),
              ],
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
    this.onEdit,
  });

  final PlaylistModel playlist;

  /// Opens the rules editor. Null unless the reader can change the rules.
  final VoidCallback? onEdit;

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
                      const Spacer(),
                      if (onEdit != null)
                        IconButton(
                          tooltip: 'Edit rules',
                          onPressed: onEdit,
                          icon: const Icon(Icons.tune_rounded),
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
                          Wrap(
                            spacing: sp.xs,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (playlist.smart) const SmartBadge(),
                              Text(
                                countLabel(count, 'track'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: t.bodySmall.copyWith(
                                  color: c.textSecondary,
                                ),
                              ),
                            ],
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
