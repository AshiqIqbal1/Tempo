import 'package:tempo/src/assistant/events.dart';

/// Tracks of one reply, gathered for display: a run from one album is shown
/// as an album card, anything else as a track card.
class CardGroup {
  const CardGroup({
    required this.items,
    required this.start,
    required this.isAlbum,
  });

  final List<AssistantCard> items;

  /// Where the first track sits in the whole reply, so a tap can play from
  /// here to the end.
  final int start;

  /// Two or more tracks in a row from the same album and artist.
  final bool isAlbum;

  String get album => items.first.album;
  String get artist => items.first.artist;
}

String _key(AssistantCard c) =>
    '${c.album.trim().toLowerCase()}\u0000${c.artist.trim().toLowerCase()}';

/// Splits [cards] into groups, keeping the order of the reply. Only tracks
/// that sit next to each other are gathered, so the assistant's own order is
/// never rearranged.
List<CardGroup> groupCards(List<AssistantCard> cards) {
  final groups = <CardGroup>[];
  var i = 0;
  while (i < cards.length) {
    var end = i + 1;
    while (end < cards.length && _key(cards[end]) == _key(cards[i])) {
      end++;
    }
    final run = cards.sublist(i, end);
    if (run.length >= 2) {
      groups.add(CardGroup(items: run, start: i, isAlbum: true));
    } else {
      groups.add(CardGroup(items: run, start: i, isAlbum: false));
    }
    i = end;
  }
  return groups;
}
