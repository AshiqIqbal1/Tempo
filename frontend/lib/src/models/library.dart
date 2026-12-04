import 'package:frontend/src/models/json.dart';
import 'package:frontend/src/theme/accent.dart';

/// One row of `GET /artists`.
class ArtistSummary {
  final String name;
  final int trackCount;

  const ArtistSummary({required this.name, required this.trackCount});

  static ArtistSummary? tryParse(Map<String, dynamic> json) => ArtistSummary(
    name: readString(json, 'artist', 'Unknown Artist'),
    trackCount: readInt(json, 'track_count') ?? 0,
  );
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
