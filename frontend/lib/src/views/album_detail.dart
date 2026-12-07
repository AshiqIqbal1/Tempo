import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/media_urls.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/accent_scope.dart';
import 'package:tempo/src/widgets/add_to_playlist.dart';
import 'package:tempo/src/widgets/album_artist_section.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/format.dart';
import 'package:tempo/src/widgets/page_header.dart';
import 'package:tempo/src/widgets/side_pane.dart';
import 'package:tempo/src/widgets/state_view.dart';
import 'package:tempo/src/widgets/state_views.dart';
import 'package:tempo/src/widgets/track_row.dart';
import 'package:tempo/src/widgets/wash.dart';

/// One album: a top row, the cover, the name, Play and Shuffle, the songs
/// with their lengths, then the artist and more of their albums, on the
/// Library's Deeper wash.
class AlbumDetailView extends ConsumerStatefulWidget {
  final String album;
  final String artist;

  /// The year shown in the top row. Null when the caller does not know it,
  /// and the page looks it up in the album list; 0 means the album has no
  /// year, and then the top row says only ALBUM.
  final int? year;
  const AlbumDetailView({
    super.key,
    required this.album,
    required this.artist,
    this.year,
  });

  @override
  ConsumerState<AlbumDetailView> createState() => _AlbumDetailViewState();
}

class _AlbumDetailViewState extends ConsumerState<AlbumDetailView> {
  /// The Deeper wash moves up with the page.
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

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
      body = SafeArea(
        bottom: false,
        child: Column(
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
        ),
      );
    } else {
      body = _content(handler, thumbnails, tracks);
    }

    return AccentScope(
      accent: watchAccentResolver(ref)(_accentHexOf(tracks)),
      child: Scaffold(body: body),
    );
  }

  /// The year for the top row: the one the caller gave, else the album list's.
  int _year() {
    final given = widget.year;
    if (given != null) return given;
    final albums = ref
        .watch(albumsProvider(ref.watch(currentServerProvider)))
        .valueOrNull;
    if (albums == null) return 0;
    for (final a in albums) {
      if (a.title == widget.album && a.artist == widget.artist) return a.year;
    }
    return 0;
  }

  Future<void> _play(TempoAudioHandler handler, List<TrackModel> tracks) async {
    await handler.loadQueue(tracks, 0);
    // Play is the album in order, even if Shuffle was on for the last one.
    if (handler.shuffleEnabled) await handler.setShuffleEnabled(false);
  }

  Widget _content(
    TempoAudioHandler handler,
    MediaUrls thumbnails,
    List<TrackModel> tracks,
  ) {
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final first = tracks.first;
    final year = _year();
    final songs = [
      _songs(handler, tracks),
      SliverToBoxAdapter(
        child: AlbumArtistSection(album: widget.album, artist: widget.artist),
      ),
      SliverToBoxAdapter(child: SizedBox(height: sp.xxl)),
    ];

    if (context.landscape) {
      return AccentWash.deep(
        child: SafeArea(
          bottom: false,
          child: SidePaneLayout(
            controller: _scroll,
            pane: (context, size) =>
                _pane(handler, thumbnails, tracks, year, size),
            slivers: [
              SliverToBoxAdapter(child: SizedBox(height: sp.xs)),
              ...songs,
            ],
          ),
        ),
      );
    }

    return AccentWash.deep(
      scroll: _scroll,
      child: SafeArea(
        bottom: false,
        child: CustomScrollView(
          controller: _scroll,
          slivers: [
            SliverToBoxAdapter(child: _topRow(year)),
            SliverToBoxAdapter(
              child: Center(child: _cover(thumbnails, first, z.albumCover)),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(z.gutter, sp.md, z.gutter, 0),
                child: _title(tracks, t.displayLarge, 3),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(z.gutter, sp.md, z.gutter, 0),
                child: _buttons(handler, tracks),
              ),
            ),
            SliverToBoxAdapter(child: SizedBox(height: sp.xs)),
            ...songs,
          ],
        ),
      ),
    );
  }

  /// Landscape: the top row, the cover with the name beside it, and the
  /// buttons, in the left pane. The cover gives way so Play stays in view on
  /// a short screen.
  Widget _pane(
    TempoAudioHandler handler,
    MediaUrls thumbnails,
    List<TrackModel> tracks,
    int year,
    Size size,
  ) {
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final rest = z.minTouch + sp.md + z.pillHeight + sp.md;
    final cover = (size.height - rest).clamp(z.albumCoverCompact, z.albumCover);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _topRow(year),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: z.gutter),
          child: Row(
            children: [
              _cover(thumbnails, tracks.first, cover),
              SizedBox(width: sp.sm),
              Expanded(child: _title(tracks, TempoTokens.type.titleLarge, 3)),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(z.gutter, sp.md, z.gutter, sp.md),
          child: _buttons(handler, tracks),
        ),
      ],
    );
  }

  /// The back arrow, and ALBUM with the year in the middle.
  Widget _topRow(int year) {
    const sp = TempoTokens.space;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: sp.xs),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            onPressed: () => Navigator.maybePop(context),
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          SizedBox(width: sp.xs),
          Expanded(
            child: Text(
              year > 0 ? 'ALBUM · $year' : 'ALBUM',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TempoTokens.type.label.copyWith(
                color: context.colors.onWash,
              ),
            ),
          ),
          SizedBox(width: sp.xs),
          // As wide as the arrow, so the label sits in the middle.
          SizedBox.square(dimension: TempoTokens.size.minTouch),
        ],
      ),
    );
  }

  Widget _cover(MediaUrls thumbnails, TrackModel first, double size) {
    return DecoratedBox(
      key: const Key('album-cover'),
      decoration: BoxDecoration(
        borderRadius: TempoTokens.radius.sleeveAll,
        boxShadow: TempoTokens.shadow.cover,
      ),
      child: TempoCover(
        url: thumbnails.artFor(first).toString(),
        accent: first.accent,
        size: size,
        radius: TempoTokens.radius.sleeveAll,
      ),
    );
  }

  /// The album name, with the artist and the song count under it.
  Widget _title(List<TrackModel> tracks, TextStyle style, int maxLines) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            widget.album,
            maxLines: maxLines,
            overflow: TextOverflow.ellipsis,
            style: style.copyWith(color: c.text),
          ),
        ),
        SizedBox(height: TempoTokens.space.xxs),
        Text(
          '${widget.artist} · ${countLabel(tracks.length, 'song')}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TempoTokens.type.body.copyWith(color: c.textSecondary),
        ),
      ],
    );
  }

  Widget _buttons(TempoAudioHandler handler, List<TrackModel> tracks) {
    const z = TempoTokens.size;
    return Row(
      children: [
        Expanded(
          child: PillButton(
            label: 'Play',
            icon: Icons.play_arrow_rounded,
            wide: true,
            height: z.pillHeight,
            onPressed: () => _play(handler, tracks),
          ),
        ),
        SizedBox(width: TempoTokens.space.sm),
        Expanded(
          child: PillButton(
            label: 'Shuffle',
            icon: Icons.shuffle_rounded,
            tonal: true,
            wide: true,
            height: z.pillHeight,
            onPressed: () => handler.loadShuffled(tracks),
          ),
        ),
      ],
    );
  }

  /// The songs, numbered, with their lengths.
  Widget _songs(TempoAudioHandler handler, List<TrackModel> tracks) {
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final c = context.colors;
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
              number: index + 1,
              playing: playingId == track.id.toString(),
              trailing: ConstrainedBox(
                constraints: BoxConstraints(minWidth: z.numberColumn + sp.xs),
                child: Text(
                  clockLabel(track.durationValue),
                  maxLines: 1,
                  textAlign: TextAlign.end,
                  style: t.numeral.copyWith(color: c.textSecondary),
                ),
              ),
              onTap: () => handler.loadQueue(tracks, index),
              onLongPress: () => showAddToPlaylistDialog(context, track),
            );
          }, childCount: tracks.length),
        );
      },
    );
  }
}
