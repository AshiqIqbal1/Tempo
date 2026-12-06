import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/media_urls.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/library.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/album_detail.dart';
import 'package:tempo/src/views/artist_detail.dart';
import 'package:tempo/src/views/playlists.dart';
import 'package:tempo/src/views/songs.dart';
import 'package:tempo/src/widgets/artist_photo.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/format.dart';
import 'package:tempo/src/widgets/page_header.dart';
import 'package:tempo/src/widgets/section_header.dart';
import 'package:tempo/src/widgets/state_view.dart';
import 'package:tempo/src/widgets/state_views.dart';
import 'package:tempo/src/widgets/track_row.dart';
import 'package:tempo/src/widgets/wash.dart';

/// "Good morning", "Good afternoon" or "Good evening" for [now].
String greetingFor(DateTime now) {
  final h = now.hour;
  if (h >= 5 && h < 12) return 'Good morning';
  if (h >= 12 && h < 18) return 'Good afternoon';
  return 'Good evening';
}

/// How many albums and artists the Library's rows load and show. The list
/// screens behind See all and All hold the rest.
const _rowPageSize = 20;

/// The Library, as the owner built it ("Where you left off"): the greeting and
/// the large title, the Continue listening hero as a tall card, Recently added
/// covers, the Artists circles, Browse as a Cover shelf (Artists, Albums,
/// Songs, Playlists) and eight Recommendations as a grid, over the Deeper wash.
/// There is no top bar and no chip row. Songs holds Shuffle and the mixes.
class Library extends ConsumerStatefulWidget {
  const Library({super.key});

  @override
  ConsumerState<Library> createState() => _LibraryState();
}

class _LibraryState extends ConsumerState<Library> {
  static const _dailyMixLength = 50;

  final _emptyRefresh = GlobalKey<RefreshIndicatorState>();

  /// The page's scroll position, so the wash scrolls away with it.
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Reloads what the Library shows. The rows are reloaded with it.
  Future<void> _refresh() async {
    final server = ref.read(currentServerProvider);
    ref.invalidate(albumsProvider(server));
    ref.invalidate(artistsProvider(server));
    ref.invalidate(playlistsProvider(server));
    ref.invalidate(smartPlaylistsProvider(server));
    try {
      final _ = await ref.refresh(libraryTracksProvider(server).future);
    } catch (e) {
      if (mounted) showErrorSnackBar(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final handler = ref.read(audioHandlerProvider);
    final server = ref.watch(currentServerProvider);
    final c = context.colors;

    return Scaffold(
      body: asyncView(
        ref.watch(libraryTracksProvider(server)),
        error: (error) => SafeArea(
          child: ErrorView(
            title: 'Could not load library',
            error: error,
            onRetry: () => ref.invalidate(libraryTracksProvider(server)),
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

          return AccentWash.deep(
            scroll: _scroll,
            child: RefreshIndicator(
              color: context.accent.color,
              backgroundColor: c.surface2,
              onRefresh: _refresh,
              child: LandscapeSafeSides(
                child: CustomScrollView(
                  controller: _scroll,
                  slivers: [
                    const SliverToBoxAdapter(child: _Heading()),
                    SliverToBoxAdapter(
                      child: _Hero(
                        handler: handler,
                        mixLength: _dailyMixLength,
                        onStartMix: () =>
                            playShuffledMix(context, ref, _dailyMixLength),
                      ),
                    ),
                    const SliverToBoxAdapter(child: _RecentlyAdded()),
                    const SliverToBoxAdapter(child: _ArtistsRow()),
                    SliverToBoxAdapter(child: _BrowseShelf(tracks: tracks)),
                    SliverToBoxAdapter(child: _Recommendations(tracks: tracks)),
                    SliverToBoxAdapter(
                      child: SizedBox(height: TempoTokens.space.xxl),
                    ),
                  ],
                ),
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
  const _Heading();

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
                          // Art too small for the card sits toward the side the
                          // text is not on, with room to the card's edge.
                          smallArtAlignment: const AlignmentDirectional(
                            0.75,
                            0,
                          ),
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

void _open(BuildContext context, Widget page) {
  Navigator.push(context, MaterialPageRoute(builder: (_) => page));
}

/// Groups digits in threes: 1200 is "1,200".
String _grouped(int n) {
  final digits = n.abs().toString();
  final out = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return out.toString();
}

/// For each artist, the first track of their first album: the cover their
/// round image shows until a photo arrives.
final _artistCoverTrackProvider = Provider.autoDispose
    .family<Map<String, int>, Uri>((ref, server) {
      final albums =
          ref.watch(albumsProvider(server)).valueOrNull ??
          const <AlbumSummary>[];
      final out = <String, int>{};
      for (final a in albums) {
        final id = a.firstTrackId;
        if (id != null) out.putIfAbsent(a.artist, () => id);
      }
      return out;
    });

/// "4 albums", "1 album", with digits grouped in threes.
String _countText(int n, String singular) =>
    '${_grouped(n)} $singular${n == 1 ? '' : 's'}';

/// The albums the library's tracks come from, once each and in the order the
/// tracks arrived. The server shuffles the tracks, so this is a fresh pick on
/// every load.
List<TrackModel> _onePerAlbum(List<TrackModel> tracks) {
  final seen = <String>{};
  return [
    for (final t in tracks)
      if (seen.add('${t.album}\u0000${t.artist}')) t,
  ];
}

/// Browse as a Cover shelf: one card each for Artists, Albums, Songs and
/// Playlists, side by side and swiped sideways. Each card is a 2 by 2 collage
/// of covers (round ones for Artists) over its name and what is behind it, and
/// opens its full list. The counts show where they are cheap: the album,
/// artist and playlist lists are already loaded for the rows around it, and
/// songs have no count without the whole library.
class _BrowseShelf extends ConsumerWidget {
  const _BrowseShelf({required this.tracks});

  final List<TrackModel> tracks;

  /// Where the Songs and Playlists collages start in the albums the tracks
  /// come from, past the eight Recommendations, so each card has covers of its
  /// own while the library has enough albums.
  static const _pickOffset = 8;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final server = ref.watch(currentServerProvider);
    final albums = ref.watch(albumsProvider(server)).valueOrNull;
    final artists = ref.watch(artistsProvider(server)).valueOrNull;
    // The same list the Playlists screen shows, smart playlists included, so
    // the count matches and the screen opens with everything it needs even if
    // the server is gone by then.
    final playlists = ref.watch(playlistTabProvider(server)).valueOrNull;
    final artistCovers = ref.watch(_artistCoverTrackProvider(server));
    final thumbnails = ref.watch(mediaUrlsProvider);

    String? thumb(int? id) =>
        id == null ? null : thumbnails.thumbnail(id).toString();

    final pool = _onePerAlbum(tracks);
    List<String?> fromPool(int start) {
      final from = pool.length > start + 4 ? start : 0;
      return [for (final t in pool.skip(from).take(4)) thumb(t.id)];
    }

    final cards = [
      _ShelfCard(
        keyName: 'browse-artists',
        title: 'Artists',
        subtitle: artists == null
            ? 'All artists'
            : _countText(artists.length, 'artist'),
        round: true,
        covers: [
          for (final a in (artists ?? const <ArtistSummary>[]).take(4))
            thumb(artistCovers[a.name]),
        ],
        photos: [
          for (final a in (artists ?? const <ArtistSummary>[]).take(4))
            _photoUrl(thumbnails, a),
        ],
        onTap: () => _open(context, const ArtistBrowser()),
      ),
      _ShelfCard(
        keyName: 'browse-albums',
        title: 'Albums',
        subtitle: albums == null
            ? 'All albums'
            : _countText(albums.length, 'album'),
        covers: [
          for (final a in (albums ?? const <AlbumSummary>[]).take(4))
            thumb(a.firstTrackId),
        ],
        onTap: () => _open(context, const AlbumBrowser()),
      ),
      _ShelfCard(
        keyName: 'browse-songs',
        title: 'Songs',
        subtitle: 'All songs',
        covers: fromPool(_pickOffset),
        onTap: () => _open(context, const SongsBrowser()),
      ),
      _ShelfCard(
        keyName: 'browse-playlists',
        title: 'Playlists',
        subtitle: playlists == null
            ? 'All playlists'
            : _countText(playlists.length, 'playlist'),
        covers: fromPool(_pickOffset + 4),
        onTap: () => _open(context, const PlaylistsView(showBack: true)),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Browse'),
        SingleChildScrollView(
          key: const Key('browse-shelf'),
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: TempoTokens.size.gutter),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                if (i > 0) SizedBox(width: TempoTokens.space.sm),
                cards[i],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// One card on the Browse shelf.
class _ShelfCard extends StatelessWidget {
  const _ShelfCard({
    required this.keyName,
    required this.title,
    required this.subtitle,
    required this.covers,
    required this.onTap,
    this.round = false,
    this.photos = const [],
  });

  /// The card's width, and the side of its collage.
  static const double side = 136;

  final String keyName;
  final String title;
  final String subtitle;

  /// Cover urls for the collage, up to four. A missing one is an accent tile.
  final List<String?> covers;
  final bool round;

  /// For the round collage: the artists' photos, drawn over their covers when
  /// there are any.
  final List<String?> photos;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    final c = context.colors;
    final cells = [
      for (var i = 0; i < 4; i++) i < covers.length ? covers[i] : null,
    ];

    final Widget collage;
    if (round) {
      const gap = 1.0;
      final cell = side / 2 - 2 * gap;
      collage = SizedBox.square(
        dimension: side,
        child: Wrap(
          children: [
            for (var i = 0; i < cells.length; i++)
              Padding(
                padding: const EdgeInsets.all(gap),
                child: ArtistPhoto(
                  url: i < photos.length ? photos[i] : null,
                  size: cell,
                  fallback: TempoCover(url: cells[i], circle: true, size: cell),
                ),
              ),
          ],
        ),
      );
    } else {
      collage = TempoMosaic(
        urls: cells,
        size: side,
        radius: TempoTokens.radius.cardAll,
      );
    }

    return Semantics(
      button: true,
      label: '$title, $subtitle',
      excludeSemantics: true,
      child: SizedBox(
        width: side,
        child: InkWell(
          key: Key(keyName),
          borderRadius: TempoTokens.radius.cardAll,
          onTap: onTap,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              collage,
              SizedBox(height: TempoTokens.space.xs),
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
                style: t.bodySmall.copyWith(color: c.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Eight picks as a grid, two to a row: a cover and the album's name on a
/// panel. They are one album each from the shuffled tracks the Library already
/// loaded, so pulling down for a refresh gives a new set. A pick opens its
/// album, and the one playing now is in the accent with its bars.
class _Recommendations extends ConsumerWidget {
  const _Recommendations({required this.tracks});

  final List<TrackModel> tracks;

  static const _count = 8;
  static const _columns = 2;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final picks = _onePerAlbum(tracks).take(_count).toList();
    if (picks.isEmpty) return const SizedBox.shrink();
    final handler = ref.read(audioHandlerProvider);
    final thumbnails = ref.watch(mediaUrlsProvider);
    final gap = TempoTokens.space.xs;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Recommendations'),
        StreamBuilder<MediaItem?>(
          stream: handler.mediaItem,
          initialData: handler.mediaItem.valueOrNull,
          builder: (context, snap) {
            final now = snap.data;
            bool playing(TrackModel t) =>
                now != null && now.album == t.album && now.artist == t.artist;
            return Padding(
              key: const Key('recommendations-grid'),
              padding: EdgeInsets.symmetric(
                horizontal: TempoTokens.size.gutter,
              ),
              child: Column(
                children: [
                  for (var r = 0; r * _columns < picks.length; r++) ...[
                    if (r > 0) SizedBox(height: gap),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var k = 0; k < _columns; k++) ...[
                            if (k > 0) SizedBox(width: gap),
                            Expanded(
                              child: r * _columns + k < picks.length
                                  ? _PickTile(
                                      index: r * _columns + k,
                                      track: picks[r * _columns + k],
                                      thumbnails: thumbnails,
                                      playing: playing(picks[r * _columns + k]),
                                    )
                                  : const SizedBox.shrink(),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

class _PickTile extends StatelessWidget {
  const _PickTile({
    required this.index,
    required this.track,
    required this.thumbnails,
    required this.playing,
  });

  final int index;
  final TrackModel track;
  final MediaUrls thumbnails;
  final bool playing;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;
    final cover = TempoTokens.size.rowCover + sp.xs;
    return Semantics(
      button: true,
      selected: playing,
      label: '${track.album}, ${track.artist}',
      excludeSemantics: true,
      child: Material(
        color: c.surface1,
        borderRadius: TempoTokens.radius.thumbAll,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('recommendation-$index'),
          onTap: () => _open(
            context,
            AlbumDetailView(album: track.album, artist: track.artist),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: cover),
            child: Row(
              children: [
                TempoCover(
                  url: thumbnails.thumbnailFor(track).toString(),
                  accent: track.accent,
                  size: cover,
                  radius: BorderRadius.zero,
                ),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: sp.xs + sp.xxs / 2,
                      vertical: sp.xs,
                    ),
                    child: Text(
                      track.album,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.chip.copyWith(
                        color: playing ? context.accent.color : c.text,
                      ),
                    ),
                  ),
                ),
                if (playing)
                  Padding(
                    padding: EdgeInsets.only(right: sp.sm),
                    child: const NowPlayingBars(),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// [dp] of text space, grown with the system font size so a large font
/// still fits under the covers.
double _textSpace(BuildContext context, double dp) =>
    dp * MediaQuery.textScalerOf(context).scale(1);

/// The first 20 albums as large covers, with See all. Hidden when the
/// library has no albums. The album list is the released `/albums` route,
/// which has no added dates and no paging: see the pull request.
class _RecentlyAdded extends ConsumerWidget {
  const _RecentlyAdded();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final server = ref.watch(currentServerProvider);
    final albumsOnServer = albumsProvider(server);
    final value = ref.watch(albumsOnServer);
    if (value.hasValue && value.requireValue.isEmpty) {
      return const SizedBox.shrink();
    }
    final albums = (value.valueOrNull ?? const <AlbumSummary>[])
        .take(_rowPageSize)
        .toList();
    final thumbnails = ref.watch(mediaUrlsProvider);
    final gutter = TempoTokens.size.gutter;
    final height =
        TempoTokens.size.cardCover +
        TempoTokens.space.sm +
        _textSpace(context, TempoTokens.size.listRow);

    final Widget body;
    if (value.hasError && !value.hasValue) {
      body = _RowError(
        message: 'Could not load albums',
        onRetry: () => ref.invalidate(albumsOnServer),
      );
    } else if (!value.hasValue) {
      body = SizedBox(
        key: const Key('recent-loading'),
        height: height,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: gutter),
          children: [
            for (var i = 0; i < 3; i++)
              Padding(
                padding: EdgeInsets.only(right: TempoTokens.space.md),
                child: SizedBox(
                  width: TempoTokens.size.cardCover,
                  child: AspectRatio(
                    aspectRatio: 1,
                    child: TempoCover(
                      url: null,
                      radius: TempoTokens.radius.cardAll,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    } else {
      body = SizedBox(
        height: height,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: gutter),
          itemCount: albums.length,
          separatorBuilder: (_, _) => SizedBox(width: TempoTokens.space.md),
          itemBuilder: (context, i) =>
              _AlbumCard(album: albums[i], thumbnails: thumbnails),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Recently added',
          actionLabel: 'See all',
          onAction: () => _open(context, const AlbumBrowser()),
        ),
        body,
      ],
    );
  }
}

class _AlbumCard extends StatelessWidget {
  const _AlbumCard({required this.album, required this.thumbnails});

  final AlbumSummary album;
  final MediaUrls thumbnails;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    final c = context.colors;
    final id = album.firstTrackId;
    return Semantics(
      button: true,
      label: '${album.title}, ${album.artist}',
      excludeSemantics: true,
      child: SizedBox(
        width: TempoTokens.size.cardCover,
        child: InkWell(
          key: Key('recent-album-${id ?? 'none'}'),
          borderRadius: TempoTokens.radius.cardAll,
          onTap: () => _open(
            context,
            AlbumDetailView(
              album: album.title,
              artist: album.artist,
              year: album.year,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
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
                    url: id == null
                        ? null
                        : thumbnails.thumbnail(id).toString(),
                    accent: album.accent,
                    radius: TempoTokens.radius.cardAll,
                  ),
                ),
              ),
              SizedBox(height: TempoTokens.space.sm),
              Text(
                album.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.cardTitle.copyWith(color: c.text),
              ),
              Text(
                album.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.bodySmall.copyWith(color: c.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The first 20 artists as round images, with All. Hidden when there are no
/// artists.
class _ArtistsRow extends ConsumerWidget {
  const _ArtistsRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final server = ref.watch(currentServerProvider);
    final artistsOnServer = artistsProvider(server);
    final value = ref.watch(artistsOnServer);
    if (value.hasValue && value.requireValue.isEmpty) {
      return const SizedBox.shrink();
    }
    final artists = (value.valueOrNull ?? const <ArtistSummary>[])
        .take(_rowPageSize)
        .toList();
    final covers = ref.watch(_artistCoverTrackProvider(server));
    final media = ref.watch(mediaUrlsProvider);
    final gutter = TempoTokens.size.gutter;
    final height =
        TempoTokens.size.artistCircle +
        TempoTokens.space.sm +
        _textSpace(context, TempoTokens.space.lg);

    final Widget body;
    if (value.hasError && !value.hasValue) {
      body = _RowError(
        message: 'Could not load artists',
        onRetry: () => ref.invalidate(artistsOnServer),
      );
    } else if (!value.hasValue) {
      body = SizedBox(
        key: const Key('artists-loading'),
        height: height,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: gutter),
          children: [
            for (var i = 0; i < 4; i++)
              SizedBox(
                width: TempoTokens.size.artistCircle + TempoTokens.space.md,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: TempoCover(
                    url: null,
                    circle: true,
                    size: TempoTokens.size.artistCircle,
                  ),
                ),
              ),
          ],
        ),
      );
    } else {
      body = SizedBox(
        height: height,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: gutter),
          itemCount: artists.length,
          itemBuilder: (context, i) {
            final id = covers[artists[i].name];
            return _ArtistCircle(
              artist: artists[i],
              photoUrl: _photoUrl(media, artists[i]),
              coverUrl: id == null ? null : media.thumbnail(id).toString(),
            );
          },
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Artists',
          actionLabel: 'All',
          onAction: () => _open(context, const ArtistBrowser()),
        ),
        body,
      ],
    );
  }
}

/// The address of an artist's photo, or null when the server sent none.
String? _photoUrl(MediaUrls media, ArtistSummary artist) {
  final hash = artist.photoHash;
  return hash == null ? null : media.artistPhoto(hash).toString();
}

class _ArtistCircle extends StatelessWidget {
  const _ArtistCircle({
    required this.artist,
    required this.coverUrl,
    this.photoUrl,
  });

  final ArtistSummary artist;

  /// The artist's photo, when the server has one.
  final String? photoUrl;

  /// A cover of the artist's, shown until there is a photo.
  final String? coverUrl;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    final c = context.colors;
    final name = artist.name;
    return Semantics(
      button: true,
      label: '$name, ${countLabel(artist.trackCount, 'track')}',
      excludeSemantics: true,
      child: SizedBox(
        width: TempoTokens.size.artistCircle + TempoTokens.space.md,
        child: InkWell(
          key: Key('artist-circle-$name'),
          customBorder: const CircleBorder(),
          onTap: () => _open(
            context,
            ArtistDetailView(
              artist: name,
              trackCount: artist.trackCount,
              photoUrl: photoUrl,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ArtistPhoto(
                url: photoUrl,
                size: TempoTokens.size.artistCircle,
                fallback: TempoCover(
                  url: coverUrl,
                  circle: true,
                  size: TempoTokens.size.artistCircle,
                ),
              ),
              SizedBox(height: TempoTokens.space.sm),
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: t.bodySmall.copyWith(color: c.text),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A row's own error: the rest of the Library still shows.
class _RowError extends StatelessWidget {
  const _RowError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: TempoTokens.size.gutter,
        vertical: TempoTokens.space.sm,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              message,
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

/// Every artist, opened from All.
class ArtistBrowser extends ConsumerWidget {
  const ArtistBrowser({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final artistsOnServer = artistsProvider(ref.watch(currentServerProvider));
    final value = ref.watch(artistsOnServer);
    final artists = value.valueOrNull ?? const <ArtistSummary>[];
    final media = ref.watch(mediaUrlsProvider);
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
                    return _ArtistRow(
                      name: a.name,
                      trackCount: a.trackCount,
                      photoUrl: _photoUrl(media, a),
                    );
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
  const _ArtistRow({
    required this.name,
    required this.trackCount,
    this.photoUrl,
  });

  final String name;
  final int trackCount;
  final String? photoUrl;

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
            builder: (_) => ArtistDetailView(
              artist: name,
              trackCount: trackCount,
              photoUrl: photoUrl,
            ),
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
                ArtistPhoto(
                  url: photoUrl,
                  size: TempoTokens.size.rowCover,
                  fallback: DecoratedBox(
                    decoration: BoxDecoration(
                      color: c.surface2,
                      shape: BoxShape.circle,
                    ),
                    child: SizedBox.square(
                      dimension: TempoTokens.size.rowCover,
                      child: Icon(Icons.person_rounded, color: c.textSecondary),
                    ),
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

/// Every album in a two column grid, opened from See all and Albums.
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
            builder: (_) =>
                AlbumDetailView(album: name, artist: artist, year: album.year),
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
