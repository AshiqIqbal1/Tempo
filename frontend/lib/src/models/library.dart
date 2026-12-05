import 'package:tempo/src/models/json.dart';
import 'package:tempo/src/theme/accent.dart';

/// One row of `GET /artists`.
class ArtistSummary {
  final String name;
  final int trackCount;

  /// Names the artist's photo: `GET /api/v1/artist-photos/{photoHash}`. Null
  /// when the server has no photo of the artist, which is the case until an
  /// admin turns artist photos on.
  final String? photoHash;

  const ArtistSummary({
    required this.name,
    required this.trackCount,
    this.photoHash,
  });

  static ArtistSummary? tryParse(Map<String, dynamic> json) => ArtistSummary(
    name: readString(json, 'artist', 'Unknown Artist'),
    trackCount: readInt(json, 'track_count') ?? 0,
    photoHash: _photoHash(json['photo_hash']),
  );

  /// The hash is a path segment of a url the app builds, so anything that is
  /// not the 64 lower-case hex digits of a SHA-256 is ignored.
  static String? _photoHash(Object? value) =>
      value is String && _hash.hasMatch(value) ? value : null;

  static final _hash = RegExp(r'^[0-9a-f]{64}$');
}

/// One row of `GET /albums`.
class AlbumSummary {
  final String title;
  final String artist;
  final int trackCount;
  final int year;

  /// A track on the album, used for its cover art. Null when unknown.
  final int? firstTrackId;

  /// `#RRGGBB` dominant colour of the cover, as the server sent it, or null.
  final String? accent;

  const AlbumSummary({
    required this.title,
    required this.artist,
    required this.trackCount,
    required this.year,
    required this.firstTrackId,
    this.accent,
  });

  static AlbumSummary? tryParse(Map<String, dynamic> json) => AlbumSummary(
    title: readString(json, 'album', 'Unknown Album'),
    artist: readString(json, 'artist', 'Unknown Artist'),
    trackCount: readInt(json, 'track_count') ?? 0,
    year: readInt(json, 'year') ?? 0,
    firstTrackId: readInt(json, 'first_track_id'),
    accent: readAccentField(json['accent']),
  );
}
