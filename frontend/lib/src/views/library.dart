import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/media_urls.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/library.dart';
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

/// The Library, as in S01-B: the greeting and title, the Continue listening
/// hero, a Browse row (Albums, Songs, Playlists), Recently added covers and
/// the Artists circles. Songs holds Shuffle and the mixes.
class Library extends ConsumerStatefulWidget {
  const Library({super.key});

  @override
  ConsumerState<Library> createState() => _LibraryState();
}

class _LibraryState extends ConsumerState<Library> {
  static const _dailyMixLength = 50;

  final _emptyRefresh = GlobalKey<RefreshIndicatorState>();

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

          return AccentWash.header(
            height: TempoTokens.size.washHeight,
            strength: TempoTokens.wash.soft,
            child: RefreshIndicator(
              color: context.accent.color,
              backgroundColor: c.surface2,
              onRefresh: _refresh,
              child: CustomScrollView(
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
                  const SliverToBoxAdapter(child: _BrowseRow()),
                  const SliverToBoxAdapter(child: _RecentlyAdded()),
                  const SliverToBoxAdapter(child: _ArtistsRow()),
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

/// The Browse row: Albums, Songs and Playlists. Each opens its full list.
/// The counts show where they are cheap: the album and playlist lists are
/// already loaded for the rows below, and songs have no count without the
/// whole library.
class _BrowseRow extends ConsumerWidget {
  const _BrowseRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final server = ref.watch(currentServerProvider);
    final albums = ref.watch(albumsProvider(server)).valueOrNull;
    // The same list the Playlists screen shows, smart playlists included, so
    // the count matches and the screen opens with everything it needs even if
    // the server is gone by then.
    final playlists = ref.watch(playlistTabProvider(server)).valueOrNull;
    final gap = SizedBox(width: TempoTokens.space.sm);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        TempoTokens.size.gutter,
        TempoTokens.space.md,
        TempoTokens.size.gutter,
        0,
      ),
      child: Row(
        children: [
          Expanded(
            child: _BrowseTile(
              keyName: 'browse-albums',
              icon: Icons.album_rounded,
              label: 'Albums',
              count: albums?.length,
              onTap: () => _open(context, const AlbumBrowser()),
            ),
          ),
          gap,
          Expanded(
            child: _BrowseTile(
              keyName: 'browse-songs',
              icon: Icons.music_note_rounded,
              label: 'Songs',
              onTap: () => _open(context, const SongsBrowser()),
            ),
          ),
          gap,
          Expanded(
            child: _BrowseTile(
              keyName: 'browse-playlists',
              icon: Icons.queue_music_rounded,
              label: 'Playlists',
              count: playlists?.length,
              onTap: () => _open(context, const PlaylistsView(showBack: true)),
            ),
          ),
        ],
      ),
    );
  }
}

class _BrowseTile extends StatelessWidget {
  const _BrowseTile({
    required this.keyName,
    required this.icon,
    required this.label,
    required this.onTap,
    this.count,
  });

  final String keyName;
  final IconData icon;
  final String label;
  final int? count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;
    final n = count;
    return Semantics(
      button: true,
      label: n == null ? label : '$label, ${_grouped(n)}',
      excludeSemantics: true,
      child: Material(
        color: c.surface1,
        borderRadius: TempoTokens.radius.cardAll,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key(keyName),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: TempoTokens.size.rowHeight),
            child: Padding(
              padding: EdgeInsets.all(sp.sm),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    icon,
                    color: context.accent.color,
                    size: TempoTokens.size.icon,
                  ),
                  SizedBox(height: sp.xs),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.titleSmall.copyWith(color: c.text),
                  ),
                  if (n != null)
                    Text(
                      _grouped(n),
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
            AlbumDetailView(album: album.title, artist: album.artist),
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
          itemBuilder: (context, i) => _ArtistCircle(
            artist: artists[i],
            photoUrl: _photoUrl(media, artists[i]),
          ),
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
  const _ArtistCircle({required this.artist, this.photoUrl});

  final ArtistSummary artist;
  final String? photoUrl;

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
                  url: null,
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
