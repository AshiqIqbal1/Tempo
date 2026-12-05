import 'package:tempo/src/models/json.dart';

/// What `GET /api/v1/artist-photos` says: the admin's setting and how far the
/// server has got. The setting is off on a new server, and while it is off the
/// server sends no artist name to the photo service.
class ArtistPhotosStatus {
  const ArtistPhotosStatus({
    required this.enabled,
    this.running = false,
    this.artists = 0,
    this.found = 0,
    this.missing = 0,
    this.pending = 0,
    this.lastError,
  });

  /// Whether the server may look artist photos up at the outside service.
  final bool enabled;

  /// Whether a lookup is in progress.
  final bool running;

  /// How many artists the app lists, and how many of them have a photo, were
  /// looked up without finding one, and are still to look up.
  final int artists;
  final int found;
  final int missing;
  final int pending;

  /// Why the last lookup stopped early, if it did.
  final String? lastError;

  /// The status in a reply, or null when the reply is not an object. A field
  /// that is missing counts as off and zero, so an odd reply never turns the
  /// setting on in the screen.
  static ArtistPhotosStatus? tryParse(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final error = readString(json, 'last_error', '');
    return ArtistPhotosStatus(
      enabled: json['enabled'] == true,
      running: json['state'] == 'running',
      artists: readInt(json, 'artists') ?? 0,
      found: readInt(json, 'found') ?? 0,
      missing: readInt(json, 'missing') ?? 0,
      pending: readInt(json, 'pending') ?? 0,
      lastError: error.isEmpty ? null : error,
    );
  }

  /// The line under the switch in Settings.
  String get summary {
    if (!enabled) return 'Off. Artist names stay on your server.';
    if (artists == 0) return 'On. No artists to look up yet.';
    final photos = '$found of $artists artists have a photo';
    if (running) return 'Looking up photos. $photos so far.';
    return switch (lastError) {
      final error? => '$photos. Stopped early: $error',
      null => photos,
    };
  }
}

/// What `POST /api/v1/artist-photos/refresh` did.
enum PhotoRefresh { started, alreadyRunning }
