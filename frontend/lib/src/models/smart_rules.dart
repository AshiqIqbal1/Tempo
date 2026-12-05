/// The rules of a smart playlist, as the server saves and reads them.
///
/// A rule left unset is not sent, so it keeps no track out. All the rules set
/// have to hold for a track to be in the playlist.
class SmartRules {
  const SmartRules({
    this.artist,
    this.album,
    this.genre,
    this.year,
    this.yearMin,
    this.yearMax,
    this.decade,
    this.playedWithinDays,
    this.minPlays,
    this.maxPlays,
    this.liked = false,
    this.addedWithinDays,
    this.order,
    this.limit,
  });

  /// Newest tracks first.
  static const orderRecentlyAdded = 'recently_added';

  /// The tracks the reader played most first.
  static const orderMostPlayed = 'most_played';

  /// A fresh shuffle, which stays the same while the list is paged.
  static const orderRandom = 'random';

  static const _orders = {orderRecentlyAdded, orderMostPlayed, orderRandom};

  final String? artist;
  final String? album;
  final String? genre;
  final int? year;
  final int? yearMin;
  final int? yearMax;
  final int? decade;
  final int? playedWithinDays;
  final int? minPlays;

  /// Zero keeps the tracks never played, so it is a rule like any other.
  final int? maxPlays;
  final bool liked;
  final int? addedWithinDays;

  /// One of the `order` constants, or null for the library's own order.
  final String? order;
  final int? limit;

  /// Whether no rule is set, so every track is in.
  bool get isEmpty => toJson().isEmpty;

  /// The rules that are set, under the names the server uses.
  Map<String, Object?> toJson() => {
    'artist': ?artist,
    'album': ?album,
    'genre': ?genre,
    'year': ?year,
    'year_min': ?yearMin,
    'year_max': ?yearMax,
    'decade': ?decade,
    'played_within_days': ?playedWithinDays,
    'min_plays': ?minPlays,
    'max_plays': ?maxPlays,
    if (liked) 'liked': true,
    'added_within_days': ?addedWithinDays,
    'order': ?order,
    'limit': ?limit,
  };

  /// Reads rules from JSON. A field that is missing or of the wrong type is
  /// left unset. Returns null when [json] is not an object.
  static SmartRules? tryParse(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    String? text(String key) {
      final v = json[key];
      return v is String && v.trim().isNotEmpty ? v : null;
    }

    int? whole(String key) {
      final v = json[key];
      return v is int ? v : null;
    }

    final order = text('order');
    return SmartRules(
      artist: text('artist'),
      album: text('album'),
      genre: text('genre'),
      year: whole('year'),
      yearMin: whole('year_min'),
      yearMax: whole('year_max'),
      decade: whole('decade'),
      playedWithinDays: whole('played_within_days'),
      minPlays: whole('min_plays'),
      maxPlays: whole('max_plays'),
      liked: json['liked'] == true,
      addedWithinDays: whole('added_within_days'),
      order: _orders.contains(order) ? order : null,
      limit: whole('limit'),
    );
  }
}
