import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/media_urls.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/library.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/album_detail.dart';
import 'package:tempo/src/views/artist_detail.dart';
import 'package:tempo/src/widgets/artist_photo.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/section_header.dart';

/// How many other albums the shelf holds.
const _shelfLimit = 20;

/// Sizes of this block on the board. They are not shared with other screens.
const _cardMinHeight = 80.0;
const _photoSize = 56.0;
const _itemWidth = 140.0;

/// Where the backend cuts an artist tag (`PrimaryArtist` in
/// `backend/internal/db/artist.go`): at a slash, or at a "feat.", "ft." or
/// "featuring" set off by spaces. Its `\s` is ASCII only, so the class is
/// spelled out here, where Dart's `\s` would also take other spaces.
final _artistSeparator = RegExp(
  r'[ \t\n\f\r]*/[ \t\n\f\r]*'
  r'|[ \t\n\f\r]+(?:feat\.|ft\.|featuring)[ \t\n\f\r]+',
  caseSensitive: false,
);

/// The lead artist of a tag as the server sends it: the text before the first
/// "/" or before " feat. ", " ft. " or " featuring ", trimmed. When that is
/// empty the whole trimmed tag stays. It is the same cut the backend makes, so
/// the name here is the name in the artist list.
String leadArtist(String tag) {
  final trimmed = tag.trim();
  final cut = _artistSeparator.firstMatch(trimmed);
  final first = (cut == null ? trimmed : trimmed.substring(0, cut.start))
      .trim();
  return first.isEmpty ? trimmed : first;
}

final _spaces = RegExp(r'\s+');

/// A name for comparing: lower case, single spaces.
String _nameKey(String name) =>
    name.trim().split(_spaces).join(' ').toLowerCase();

/// The albums by [artist]'s lead artist other than [album] itself, newest
/// first with the unknown years last, then by title, at most [_shelfLimit].
List<AlbumSummary> _otherAlbums(
  List<AlbumSummary> all,
  String album,
  String artist,
) {
  final lead = _nameKey(leadArtist(artist));
  if (lead.isEmpty) return const [];
  final others = [
    for (final a in all)
      if (_nameKey(leadArtist(a.artist)) == lead &&
          !(a.title == album && a.artist == artist))
        a,
  ];
  others.sort((a, b) {
    if (a.year != b.year) {
      if (a.year == 0) return 1;
      if (b.year == 0) return -1;
      return b.year.compareTo(a.year);
    }
    final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
    return byTitle != 0 ? byTitle : a.title.compareTo(b.title);
  });
  return others.take(_shelfLimit).toList();
}

void _open(BuildContext context, Widget page) {
  Navigator.push(context, MaterialPageRoute(builder: (_) => page));
}

/// What sits under the songs of an album: a card for the artist, then the
/// artist's other albums as a shelf.
///
/// [album] is this album's title and [artist] its artist tag exactly as the
/// server sends it, so it may be "A / B" or "A feat. B". The block is about
/// the lead artist ([leadArtist]) and leaves this album out of the shelf.
///
/// When the artist has no other album, or the album list is loading or
/// failed, it is [SizedBox.shrink]: neither the card nor the shelf shows. The
/// block adds no space at its end; the page does.
class AlbumArtistSection extends ConsumerWidget {
  const AlbumArtistSection({
    super.key,
    required this.album,
    required this.artist,
  });

  final String album;
  final String artist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final server = ref.watch(currentServerProvider);
    final albums = ref.watch(albumsProvider(server)).valueOrNull;
    final artists = ref.watch(artistsProvider(server)).valueOrNull;
    final media = ref.watch(mediaUrlsProvider);
    if (albums == null) return const SizedBox.shrink();
    final others = _otherAlbums(albums, album, artist);
    if (others.isEmpty) return const SizedBox.shrink();

    final lead = leadArtist(artist);
    final listed = _listed(artists ?? const [], lead);
    final hash = listed?.photoHash;
    final photoUrl = hash == null ? null : media.artistPhoto(hash).toString();
    final trackCount =
        listed?.trackCount ?? _countFromAlbums(albums, others, album, artist);
    void openArtist() => _open(
      context,
      ArtistDetailView(
        artist: lead,
        trackCount: trackCount,
        photoUrl: photoUrl,
      ),
    );

    final newest = others.first;
    final gutter = TempoTokens.size.gutter;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, TempoTokens.space.lg, gutter, 0),
          child: _ArtistCard(
            name: lead,
            photoUrl: photoUrl,
            coverUrl: _coverUrl(media, newest),
            coverAccent: newest.accent,
            onTap: openArtist,
          ),
        ),
        SectionHeader(
          title: 'More from $lead',
          actionLabel: 'See all',
          onAction: openArtist,
        ),
        SingleChildScrollView(
          key: const Key('album-more-shelf'),
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < others.length; i++) ...[
                if (i > 0) SizedBox(width: TempoTokens.space.sm),
                _ShelfAlbum(
                  index: i,
                  album: others[i],
                  coverUrl: _coverUrl(media, others[i]),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// The address of [album]'s cover, or null when no track is known.
  static String? _coverUrl(MediaUrls media, AlbumSummary album) {
    final id = album.firstTrackId;
    return id == null ? null : media.thumbnail(id).toString();
  }

  /// The artist list's entry for [lead], if the server has one.
  static ArtistSummary? _listed(List<ArtistSummary> artists, String lead) {
    final key = _nameKey(lead);
    for (final a in artists) {
      if (_nameKey(a.name) == key) return a;
    }
    return null;
  }

  /// A track count worked out from the album list, for a server whose artist
  /// list does not have this artist: the other albums, and this one when it is
  /// in the list.
  static int _countFromAlbums(
    List<AlbumSummary> all,
    List<AlbumSummary> others,
    String album,
    String artist,
  ) {
    var total = 0;
    for (final a in others) {
      total += a.trackCount;
    }
    for (final a in all) {
      if (a.title == album && a.artist == artist) return total + a.trackCount;
    }
    return total;
  }
}

/// The artist as a card: photo, name, and a line that says the card opens
/// their albums.
class _ArtistCard extends StatelessWidget {
  const _ArtistCard({
    required this.name,
    required this.photoUrl,
    required this.coverUrl,
    required this.coverAccent,
    required this.onTap,
  });

  final String name;
  final String? photoUrl;

  /// A cover of the artist's, shown until there is a photo, or without one.
  final String? coverUrl;
  final String? coverAccent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    final sp = TempoTokens.space;
    final c = context.colors;
    return Semantics(
      button: true,
      label: 'Artist $name, see all albums',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: c.surface1,
        borderRadius: TempoTokens.radius.cardAll,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const Key('album-artist-card'),
          onTap: onTap,
          excludeFromSemantics: true,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: _cardMinHeight),
            child: Padding(
              padding: EdgeInsets.all(sp.sm),
              child: Row(
                children: [
                  ArtistPhoto(
                    url: photoUrl,
                    size: _photoSize,
                    fallback: TempoCover(
                      url: coverUrl,
                      accent: coverAccent,
                      circle: true,
                      size: _photoSize,
                    ),
                  ),
                  SizedBox(width: sp.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.cardTitle.copyWith(color: c.text),
                        ),
                        Text(
                          'See all albums',
                          style: t.bodySmall.copyWith(color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: TempoTokens.size.icon,
                    color: c.textSecondary,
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

/// One album on the shelf: its cover, title and year.
class _ShelfAlbum extends StatelessWidget {
  const _ShelfAlbum({
    required this.index,
    required this.album,
    required this.coverUrl,
  });

  final int index;
  final AlbumSummary album;
  final String? coverUrl;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    final c = context.colors;
    final year = album.year;
    void open() => _open(
      context,
      AlbumDetailView(
        album: album.title,
        artist: album.artist,
        year: year == 0 ? null : year,
      ),
    );
    return Semantics(
      button: true,
      label: year == 0 ? album.title : '${album.title}, $year',
      excludeSemantics: true,
      onTap: open,
      child: SizedBox(
        width: _itemWidth,
        child: InkWell(
          key: Key('album-more-$index'),
          borderRadius: TempoTokens.radius.cardAll,
          onTap: open,
          excludeFromSemantics: true,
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
                    url: coverUrl,
                    accent: album.accent,
                    radius: TempoTokens.radius.cardAll,
                  ),
                ),
              ),
              SizedBox(height: TempoTokens.space.xs),
              Text(
                album.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: t.cardTitle.copyWith(color: c.text),
              ),
              if (year != 0)
                Text(
                  '$year',
                  style: t.bodySmall.copyWith(color: c.textSecondary),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
