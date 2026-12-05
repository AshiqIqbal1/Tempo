import 'package:tempo/src/models/json.dart';
import 'package:tempo/src/theme/accent.dart';

class TrackModel {
  final int id;
  final String title;
  final String artist;
  final String album;
  final double duration;

  /// `#RRGGBB` dominant colour of the cover, as the server sent it. Null
  /// when the server does not send one (or sends something that is not a
  /// string); `resolveAccent` turns it into the colour to draw.
  final String? accent;

  const TrackModel({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.duration,
    this.accent,
  });

  /// Parses a track, or returns null when it has no usable id. Missing or
  /// malformed text fields fall back to the server's "Unknown" labels.
  static TrackModel? tryParse(Map<String, dynamic> json) {
    final id = readInt(json, 'id');
    if (id == null) return null;
    return TrackModel(
      id: id,
      title: readString(json, 'title', 'Unknown Title'),
      artist: readString(json, 'artist', 'Unknown Artist'),
      album: readString(json, 'album', 'Unknown Album'),
      duration: readDouble(json, 'duration', 0),
      accent: readAccentField(json['accent']),
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'duration': duration,
    'accent': ?accent,
  };

  Duration get durationValue =>
      Duration(milliseconds: (duration * 1000).toInt());
}
