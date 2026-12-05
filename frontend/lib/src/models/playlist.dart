import 'package:tempo/src/models/json.dart';
import 'package:tempo/src/models/smart_rules.dart';

class PlaylistModel {
  final int id;
  final String name;
  final int trackCount;

  /// A smart playlist fills itself from rules, so its tracks cannot be added
  /// to or removed by hand.
  final bool smart;

  /// One the server makes for everyone (a decade, Recently added...). It can
  /// be neither edited nor deleted.
  final bool builtIn;

  /// The rules of a smart playlist the reader made, else null.
  final SmartRules? rules;

  const PlaylistModel({
    required this.id,
    required this.name,
    required this.trackCount,
    this.smart = false,
    this.builtIn = false,
    this.rules,
  });

  /// Whether the reader can change the rules of this playlist.
  bool get editable => smart && !builtIn && rules != null;

  /// Parses a playlist, or returns null when it has no usable id.
  static PlaylistModel? tryParse(Map<String, dynamic> json) {
    final id = readInt(json, 'id');
    if (id == null) return null;
    return PlaylistModel(
      id: id,
      name: readString(json, 'name', 'Untitled playlist'),
      trackCount: readInt(json, 'track_count') ?? 0,
      smart: json['smart'] == true,
      builtIn: json['builtin'] == true,
      rules: SmartRules.tryParse(json['rules']),
    );
  }
}
