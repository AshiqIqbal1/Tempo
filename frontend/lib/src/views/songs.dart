import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/api/media_urls.dart';
import 'package:frontend/src/audio/handler.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/add_to_playlist.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:frontend/src/widgets/format.dart';
import 'package:frontend/src/widgets/page_header.dart';
import 'package:frontend/src/widgets/section_header.dart';
import 'package:frontend/src/widgets/state_view.dart';
import 'package:frontend/src/widgets/state_views.dart';
import 'package:frontend/src/widgets/track_row.dart';

/// Songs per page of the Songs list. The released `/tracks` route pages by
/// offset; a page shorter than this is the last.
const songsPageSize = 100;

/// How many shuffled tracks the Shuffle button queues.
const shuffleAllLength = 500;

/// Asks the server for a shuffled mix of [count] tracks and starts playing
/// it. A failure shows a message and plays nothing.
Future<void> playShuffledMix(
  BuildContext context,
  WidgetRef ref,
  int count,
) async {
  final handler = ref.read(audioHandlerProvider);
  final repo = ref.read(libraryRepositoryProvider);
  try {
    final tracks = await repo.shuffledTracks(limit: count);
    if (tracks.isNotEmpty) await handler.loadQueue(tracks, 0);
  } catch (e) {
    if (context.mounted) showErrorSnackBar(context, e);
  }
}

/// Queues a window of 25 tracks either side of [index], starting at it, so
/// the queue stays short however long the list is.
void playWindow(TempoAudioHandler handler, List<TrackModel> tracks, int index) {
  const window = 25;
  final start = (index - window).clamp(0, tracks.length);
  final end = (index + window + 1).clamp(0, tracks.length);
  handler.loadQueue(tracks.sublist(start, end), index - start);
}

/// The Songs list, opened from the Browse row. It has Shuffle and the three
/// mixes (Daily Mix, Discovery, Long Play), then every song in library
/// order, a page at a time. Each page is asked for when the list nears its
/// end.
class SongsBrowser extends ConsumerStatefulWidget {
  const SongsBrowser({super.key});

  @override
  ConsumerState<SongsBrowser> createState() => _SongsBrowserState();
}

class _SongsBrowserState extends ConsumerState<SongsBrowser> {
  /// How close to the end, in dp, the next page starts loading.
  static const _prefetchExtent = 600.0;

  final _scroll = ScrollController();
  final List<TrackModel> _songs = [];
  int _nextOffset = 0;
  bool _loading = true;
  bool _hasMore = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_maybeLoadMore);
    // Starts with the spinner showing, so the first frame is not empty.
    _fetch();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Fetches the next page, unless one is already loading or none is left.
  Future<void> _loadNext() {
    if (_loading || !_hasMore) return Future.value();
    setState(() => _loading = true);
    return _fetch();
  }

  Future<void> _fetch() async {
    final repo = ref.read(libraryRepositoryProvider);
    try {
      final page = await repo.tracksPage(
        offset: _nextOffset,
        limit: songsPageSize,
      );
      if (!mounted) return;
      setState(() {
        _songs.addAll(page);
        _nextOffset += songsPageSize;
        _hasMore = page.length == songsPageSize;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  void _maybeLoadMore() {
    // After a failure the list waits for Retry rather than retrying on
    // every scroll.
    if (_error != null || !_scroll.hasClients) return;
    if (_scroll.position.extentAfter < _prefetchExtent) _loadNext();
  }

  /// Starts again from the first page.
  Future<void> _refresh() async {
    setState(() {
      _songs.clear();
      _nextOffset = 0;
      _hasMore = true;
      _error = null;
      _loading = true;
    });
    await _fetch();
  }

  @override
  Widget build(BuildContext context) {
    final handler = ref.read(audioHandlerProvider);
    final thumbnails = ref.watch(mediaUrlsProvider);
    final c = context.colors;
    final empty = _songs.isEmpty;
    final firstPageFailed = empty && _error != null;
    final noSongs = empty && !_loading && _error == null && !_hasMore;

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          color: context.accent.color,
          backgroundColor: c.surface2,
          onRefresh: _refresh,
          child: CustomScrollView(
            controller: _scroll,
            slivers: [
              SliverToBoxAdapter(
                child: PageHeader(
                  title: 'Songs',
                  subtitle: _hasMore || empty
                      ? null
                      : countLabel(_songs.length, 'track'),
                ),
              ),
              SliverToBoxAdapter(
                child: _ShuffleRow(
                  onPressed: () =>
                      playShuffledMix(context, ref, shuffleAllLength),
                ),
              ),
              const SliverToBoxAdapter(child: SectionHeader(title: 'Mixes')),
              SliverToBoxAdapter(
                child: _MixRow(
                  onMix: (count) => playShuffledMix(context, ref, count),
                ),
              ),
              if (!empty) ...[
                const SliverToBoxAdapter(
                  child: SectionHeader(title: 'All songs'),
                ),
                _SongRows(
                  songs: _songs,
                  handler: handler,
                  thumbnails: thumbnails,
                  onPlay: (i) => playWindow(handler, _songs, i),
                ),
              ],
              if (firstPageFailed)
                SliverFillRemaining(
                  hasScrollBody: true,
                  child: ErrorView(
                    title: 'Could not load songs',
                    error: _error!,
                    onRetry: _refresh,
                  ),
                )
              else if (noSongs)
                SliverFillRemaining(
                  hasScrollBody: true,
                  child: TempoStateView(
                    icon: Icons.music_note_rounded,
                    title: 'No songs yet',
                    body: 'Songs appear once your music has been scanned.',
                  ),
                )
              else if (empty)
                const SliverToBoxAdapter(child: _PageSpinner())
              else if (_loading)
                const SliverToBoxAdapter(child: _PageSpinner())
              else if (_error != null)
                SliverToBoxAdapter(child: _MoreFailed(onRetry: _loadNext)),
              SliverToBoxAdapter(
                child: SizedBox(height: TempoTokens.space.xxl),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The Shuffle pill: a shuffled queue of the whole library.
class _ShuffleRow extends StatelessWidget {
  const _ShuffleRow({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        TempoTokens.size.gutter,
        TempoTokens.space.xs,
        TempoTokens.size.gutter,
        TempoTokens.space.xs,
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: PillButton(
          label: 'Shuffle',
          icon: Icons.shuffle_rounded,
          onPressed: onPressed,
        ),
      ),
    );
  }
}

/// The three mixes that used to sit on the Library.
class _MixRow extends StatelessWidget {
  const _MixRow({required this.onMix});

  final ValueChanged<int> onMix;

  @override
  Widget build(BuildContext context) {
    final gap = SizedBox(width: TempoTokens.space.sm);
    return SizedBox(
      height: TempoTokens.size.cardCover,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: TempoTokens.size.gutter),
        children: [
          _MixCard(
            title: 'Daily Mix',
            subtitle: 'Your favourites shuffled',
            icon: Icons.shuffle_rounded,
            onTap: () => onMix(50),
          ),
          gap,
          _MixCard(
            title: 'Discovery',
            subtitle: 'Random deep cuts',
            icon: Icons.explore_rounded,
            onTap: () => onMix(30),
          ),
          gap,
          _MixCard(
            title: 'Long Play',
            subtitle: '100 track marathon',
            icon: Icons.all_inclusive_rounded,
            onTap: () => onMix(100),
          ),
        ],
      ),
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

/// The song rows. One listener for the whole list, not one per row, so only
/// the row that is playing shows the bars.
class _SongRows extends StatelessWidget {
  const _SongRows({
    required this.songs,
    required this.handler,
    required this.thumbnails,
    required this.onPlay,
  });

  final List<TrackModel> songs;
  final TempoAudioHandler handler;
  final MediaUrls thumbnails;
  final ValueChanged<int> onPlay;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<MediaItem?>(
      stream: handler.mediaItem,
      initialData: handler.mediaItem.valueOrNull,
      builder: (context, snap) {
        final playingId = snap.data?.id;
        return SliverList(
          delegate: SliverChildBuilderDelegate((context, index) {
            final track = songs[index];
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
          }, childCount: songs.length),
        );
      },
    );
  }
}

class _PageSpinner extends StatelessWidget {
  const _PageSpinner();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: TempoTokens.space.lg),
      child: Center(
        child: SizedBox.square(
          dimension: TempoTokens.size.iconLarge,
          child: CircularProgressIndicator(
            strokeWidth: TempoTokens.size.spinnerStroke,
            color: context.accent.color,
          ),
        ),
      ),
    );
  }
}

/// The footer when a later page failed: the songs so far stay, and Retry
/// asks for the page again.
class _MoreFailed extends StatelessWidget {
  const _MoreFailed({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: TempoTokens.size.gutter,
        vertical: TempoTokens.space.md,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Could not load more songs',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TempoTokens.type.bodySmall.copyWith(
                color: context.colors.textSecondary,
              ),
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }
}
