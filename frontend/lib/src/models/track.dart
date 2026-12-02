import 'package:frontend/src/models/json.dart';

class TrackModel {
  final int id;
  final String title;
  final String artist;
  final String album;
  final double duration;

  const TrackModel({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.duration,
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
    );
  }

  Duration get durationValue =>
      Duration(milliseconds: (duration * 1000).toInt());
}
