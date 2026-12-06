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
import 'package:tempo/src/widgets/artist_photo.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/format.dart';
import 'package:tempo/src/widgets/page_header.dart';
import 'package:tempo/src/widgets/section_header.dart';
import 'package:tempo/src/widgets/side_pane.dart';
import 'package:tempo/src/widgets/state_view.dart';
import 'package:tempo/src/widgets/state_views.dart';
import 'package:tempo/src/widgets/track_row.dart';
import 'package:tempo/src/widgets/wash.dart';

class ArtistDetailView extends ConsumerStatefulWidget {
  final String artist;
  final int trackCount;

  /// The address of the artist's photo, from the artist list. Null when the
  /// server has none, and the header is the fan of album covers as before.
  final String? photoUrl;
  const ArtistDetailView({
    super.key,
    required this.artist,
    required this.trackCount,
    this.photoUrl,
  });

  @override
  ConsumerState<ArtistDetailView> createState() => _ArtistDetailViewState();
}

class _ArtistDetailViewState extends ConsumerState<ArtistDetailView> {
  /// One track for each album, in the order the albums first appear.
  static List<TrackModel> _albumTracksOf(List<TrackModel> tracks) {
    final seen = <String>{};
    return [
      for (final t in tracks)
        if (seen.add(t.album)) t,
    ];
  }

  /// The page takes the colour of the artist's first cover that has one.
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
    final tracksOnServer = artistTracksProvider((
      server: ref.watch(currentServerProvider),
      artist: widget.artist,
    ));
    final value = ref.watch(tracksOnServer);
    final tracks = value.valueOrNull ?? const <TrackModel>[];

    final Widget body;
    if (tracks.isEmpty) {
      body = Column(
        children: [
          PageHeader(title: widget.artist),
          Expanded(
            child: asyncView(
              value,
              error: (error) => ErrorView(
                title: 'Could not load tracks',
                error: error,
                onRetry: () => ref.invalidate(tracksOnServer),
              ),
              data: (_) => const TempoStateView(
                icon: Icons.person_rounded,
                title: 'No songs yet',
                body: 'This artist has nothing in your library.',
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
    final albums = _albumTracksOf(tracks);
    final songs = [
      const SliverToBoxAdapter(child: SectionHeader(title: 'Songs')),
      _songs(handler, thumbnails, tracks),
      SliverToBoxAdapter(child: SizedBox(height: TempoTokens.space.xxl)),
    ];

    final Widget page;
    if (context.landscape) {
      page = SidePaneLayout(
        pane: (context, size) =>
            _pane(handler, thumbnails, tracks, albums, size),
        slivers: songs,
      );
    } else {
      page = CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: _header(thumbnails, albums)),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: TempoTokens.size.gutter,
              ),
              child: _name(handler, tracks, albums, t.displayLarge),
            ),
          ),
          ...songs,
        ],
      );
    }
    return AccentWash.header(
      height: TempoTokens.size.washHeight,
      strength: TempoTokens.wash.medium,
      child: page,
    );
  }

  /// Landscape: the fan, the name and Play all in the left pane. The fan
  /// shrinks, keeping its shape, so Play stays in view on a short screen.
  Widget _pane(
    TempoAudioHandler handler,
    MediaUrls thumbnails,
    List<TrackModel> tracks,
    List<TrackModel> albums,
    Size size,
  ) {
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final fan = (size.height - z.fab - sp.md).clamp(
      z.artistFanHeight / 2,
      z.artistFanHeight,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(thumbnails, albums, scaled: Size(size.width, fan)),
        Padding(
          padding: EdgeInsets.fromLTRB(z.gutter, 0, z.gutter, sp.md),
          child: _name(handler, tracks, albums, TempoTokens.type.titleLarge),
        ),
      ],
    );
  }

  /// The fan of covers with the back arrow over it. [scaled] draws the fan
  /// shrunk to fit that size.
  Widget _header(
    MediaUrls thumbnails,
    List<TrackModel> albums, {
    Size? scaled,
  }) {
    Widget fan = _CoverFan(
      tracks: albums.take(3).toList(),
      urls: thumbnails,
      photoUrl: widget.photoUrl,
    );
    if (scaled != null) {
      final full =
          scaled.width * TempoTokens.size.artistFanHeight / scaled.height;
      fan = SizedBox.fromSize(
        size: scaled,
        child: FittedBox(
          child: SizedBox(width: full, child: fan),
        ),
      );
    }
    return Stack(
      children: [
        fan,
        PositionedDirectional(
          top: 0,
          start: TempoTokens.space.xs,
          child: IconButton(
            tooltip: 'Back',
            onPressed: () => Navigator.maybePop(context),
            icon: const Icon(Icons.arrow_back_rounded),
          ),
        ),
      ],
    );
  }

  /// The artist's name and counts, with Play all beside them.
  Widget _name(
    TempoAudioHandler handler,
    List<TrackModel> tracks,
    List<TrackModel> albums,
    TextStyle style,
  ) {
    final c = context.colors;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  widget.artist,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: style.copyWith(color: c.text),
                ),
              ),
              Text(
                '${countLabel(albums.length, 'album')} · '
                '${countLabel(tracks.length, 'song')}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TempoTokens.type.bodySmall.copyWith(
                  color: c.textSecondary,
                ),
              ),
            ],
          ),
        ),
        SizedBox(width: TempoTokens.space.sm),
        PlayFab(
          semanticLabel: 'Play all',
          onPressed: () => handler.loadQueue(tracks, 0),
        ),
      ],
    );
  }

  Widget _songs(
    TempoAudioHandler handler,
    MediaUrls thumbnails,
    List<TrackModel> tracks,
  ) {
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
              subtitle: track.album,
              coverUrl: thumbnails.thumbnailFor(track).toString(),
              coverAccent: track.accent,
              playing: playingId == track.id.toString(),
              onTap: () => handler.loadQueue(tracks, index),
              onLongPress: () => showAddToPlaylistDialog(context, track),
            );
          }, childCount: tracks.length),
        );
      },
    );
  }
}

/// Up to three album covers fanned out: the first album level in the
/// middle, the others tilted behind it to either side. With the artist's
/// [photoUrl] the photo takes the middle and the first two albums tilt behind
/// it, so the header keeps its shape; the middle falls back to the first
/// album's cover while the photo loads or if it cannot be had.
class _CoverFan extends StatelessWidget {
  const _CoverFan({required this.tracks, required this.urls, this.photoUrl});

  /// One track for each album, the first album first.
  final List<TrackModel> tracks;
  final MediaUrls urls;
  final String? photoUrl;

  @override
  Widget build(BuildContext context) {
    const z = TempoTokens.size;
    // The albums behind the middle: the second and third, or with a photo the
    // first and second.
    final behind = photoUrl == null ? tracks.skip(1).toList() : tracks;
    return SizedBox(
      key: const Key('artist-fan'),
      height: z.artistFanHeight,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final centre = (constraints.maxWidth - z.artistFanCenterCover) / 2;
          return Stack(
            children: [
              // Painted first so the middle sits on top.
              if (behind.length > 1)
                Positioned(
                  right: z.artistFanInset,
                  top: z.artistFanSideTopRight,
                  child: _tilted(2, behind[1], z.artistFanTiltRight),
                ),
              if (behind.isNotEmpty)
                Positioned(
                  left: z.artistFanInset,
                  top: z.artistFanSideTopLeft,
                  child: _tilted(1, behind[0], z.artistFanTiltLeft),
                ),
              if (tracks.isNotEmpty)
                Positioned(
                  left: centre,
                  top: z.artistFanCenterTop,
                  child: _cover(0, tracks[0], z.artistFanCenterCover),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _tilted(int index, TrackModel track, double angle) => Transform.rotate(
    angle: angle,
    child: _cover(index, track, TempoTokens.size.artistFanCover),
  );

  Widget _cover(int index, TrackModel track, double side) {
    return DecoratedBox(
      key: Key('fan-cover-$index'),
      decoration: BoxDecoration(
        borderRadius: TempoTokens.radius.cardAll,
        boxShadow: index == 0
            ? TempoTokens.shadow.coverLarge
            : TempoTokens.shadow.cover,
      ),
      child: _face(index, track, side),
    );
  }

  /// What a slot shows: the album's cover, or in the middle the photo of the
  /// artist over that cover.
  Widget _face(int index, TrackModel track, double side) {
    final cover = TempoCover(
      url: urls.artFor(track).toString(),
      accent: track.accent,
      size: side,
      radius: TempoTokens.radius.cardAll,
    );
    if (index != 0) return cover;
    return ArtistPhoto(
      url: photoUrl,
      size: side,
      circle: false,
      radius: TempoTokens.radius.cardAll,
      fallback: cover,
    );
  }
}
