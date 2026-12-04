import 'package:frontend/src/models/json.dart';

class PlaylistModel {
  final int id;
  final String name;
  final int trackCount;

  const PlaylistModel({
    required this.id,
    required this.name,
    required this.trackCount,
  });

  /// Parses a playlist, or returns null when it has no usable id.
  static PlaylistModel? tryParse(Map<String, dynamic> json) {
    final id = readInt(json, 'id');
    if (id == null) return null;
    return PlaylistModel(
      id: id,
      name: readString(json, 'name', 'Untitled playlist'),
      trackCount: readInt(json, 'track_count') ?? 0,
    );
  }
}
