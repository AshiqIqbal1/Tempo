import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/card_groups.dart';
import 'package:tempo/src/assistant/events.dart';

AssistantCard _c(int id, String album, [String artist = 'Artist']) =>
    AssistantCard(id: id, title: 'T$id', artist: artist, album: album);

void main() {
  group('groupCards', () {
    test('one track is a track, not an album', () {
      final groups = groupCards([_c(1, 'Blue')]);
      expect(groups, hasLength(1));
      expect(groups.single.isAlbum, isFalse);
      expect(groups.single.items.single.id, 1);
    });

    test('two or more in a row from one album are an album card', () {
      final groups = groupCards([_c(1, 'Blue'), _c(2, 'Blue'), _c(3, 'Blue')]);
      expect(groups, hasLength(1));
      expect(groups.single.isAlbum, isTrue);
      expect(groups.single.album, 'Blue');
      expect(groups.single.artist, 'Artist');
      expect(groups.single.items.map((c) => c.id), [1, 2, 3]);
    });

    test('the order of the reply is kept; an album is not gathered from far '
        'apart', () {
      final groups = groupCards([_c(1, 'Blue'), _c(2, 'Red'), _c(3, 'Blue')]);
      expect(groups.map((g) => g.items.map((c) => c.id).toList()), [
        [1],
        [2],
        [3],
      ]);
      expect(groups.every((g) => !g.isAlbum), isTrue);
    });

    test('the same album name by other artists is not one album', () {
      final groups = groupCards([
        _c(1, 'Greatest Hits', 'Ana'),
        _c(2, 'Greatest Hits', 'Ben'),
      ]);
      expect(groups, hasLength(2));
    });

    test('each group knows where it starts in the whole list', () {
      final groups = groupCards([
        _c(1, 'Solo'),
        _c(2, 'Blue'),
        _c(3, 'Blue'),
        _c(4, 'Other'),
      ]);
      expect(groups.map((g) => g.start), [0, 1, 3]);
    });

    test('nothing in, nothing out', () {
      expect(groupCards(const []), isEmpty);
    });

    test('album and artist are compared as written, ignoring case and '
        'edge spaces', () {
      final groups = groupCards([_c(1, 'Blue '), _c(2, 'blue')]);
      expect(groups, hasLength(1));
      expect(groups.single.isAlbum, isTrue);
    });
  });
}
