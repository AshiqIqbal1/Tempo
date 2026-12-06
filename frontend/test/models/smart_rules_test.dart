import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/models/playlist.dart';
import 'package:tempo/src/models/smart_rules.dart';

void main() {
  group('SmartRules.toJson', () {
    test('no rules is an empty object', () {
      expect(const SmartRules().toJson(), isEmpty);
      expect(const SmartRules().isEmpty, isTrue);
    });

    test('only the rules that are set are sent', () {
      const rules = SmartRules(
        genre: 'rock',
        decade: 1990,
        liked: true,
        limit: 50,
        order: SmartRules.orderRandom,
      );
      expect(rules.toJson(), {
        'genre': 'rock',
        'decade': 1990,
        'liked': true,
        'order': 'random',
        'limit': 50,
      });
      expect(rules.isEmpty, isFalse);
    });

    test('liked left off is not sent, so it does not mean "not liked"', () {
      expect(const SmartRules(artist: 'Radiohead').toJson(), {
        'artist': 'Radiohead',
      });
    });

    test('max_plays 0 is sent: it is the rule for never played', () {
      expect(const SmartRules(maxPlays: 0).toJson(), {'max_plays': 0});
      expect(const SmartRules(maxPlays: 0).isEmpty, isFalse);
    });

    test('every rule has its server name', () {
      const rules = SmartRules(
        artist: 'a',
        album: 'b',
        genre: 'c',
        year: 1997,
        yearMin: 1990,
        yearMax: 1999,
        decade: 1990,
        playedWithinDays: 7,
        minPlays: 2,
        maxPlays: 9,
        liked: true,
        addedWithinDays: 30,
        order: SmartRules.orderMostPlayed,
        limit: 5,
      );
      expect(rules.toJson(), {
        'artist': 'a',
        'album': 'b',
        'genre': 'c',
        'year': 1997,
        'year_min': 1990,
        'year_max': 1999,
        'decade': 1990,
        'played_within_days': 7,
        'min_plays': 2,
        'max_plays': 9,
        'liked': true,
        'added_within_days': 30,
        'order': 'most_played',
        'limit': 5,
      });
    });
  });

  group('SmartRules.tryParse', () {
    test('reads what toJson writes', () {
      const rules = SmartRules(
        artist: 'a',
        year: 1997,
        maxPlays: 0,
        liked: true,
        order: SmartRules.orderRecentlyAdded,
        limit: 12,
      );
      final back = SmartRules.tryParse(rules.toJson())!;
      expect(back.toJson(), rules.toJson());
      expect(back.maxPlays, 0);
    });

    test('a missing or wrong-typed field is left unset', () {
      final rules = SmartRules.tryParse({
        'artist': 5,
        'year': '1997',
        'limit': 1.5,
        'liked': 'yes',
        'genre': '  ',
        'decade': 1980,
      })!;
      expect(rules.toJson(), {'decade': 1980});
    });

    test('anything that is not an object has no rules', () {
      expect(SmartRules.tryParse(null), isNull);
      expect(SmartRules.tryParse('rock'), isNull);
      expect(SmartRules.tryParse(const <Object>[]), isNull);
    });

    test('an order the app does not know is dropped', () {
      expect(SmartRules.tryParse({'order': 'loudest'})!.order, isNull);
      expect(SmartRules.tryParse({'order': 'path'})!.order, isNull);
    });
  });

  group('PlaylistModel smart fields', () {
    test('an ordinary playlist is not smart', () {
      final p = PlaylistModel.tryParse({
        'id': 1,
        'name': 'Gym',
        'track_count': 4,
      })!;
      expect(p.smart, isFalse);
      expect(p.builtIn, isFalse);
      expect(p.rules, isNull);
      expect(p.editable, isFalse);
    });

    test('a built-in smart playlist has a negative id and no rules', () {
      final p = PlaylistModel.tryParse({
        'id': -1,
        'name': 'Recently added',
        'track_count': 100,
        'smart': true,
        'builtin': true,
      })!;
      expect(p.smart, isTrue);
      expect(p.builtIn, isTrue);
      expect(p.rules, isNull);
      expect(p.editable, isFalse);
    });

    test(
      'a smart playlist of the user carries its rules and can be edited',
      () {
        final p = PlaylistModel.tryParse({
          'id': 8,
          'name': '90s rock',
          'track_count': 31,
          'smart': true,
          'rules': {'genre': 'rock', 'decade': 1990},
        })!;
        expect(p.smart, isTrue);
        expect(p.builtIn, isFalse);
        expect(p.rules!.genre, 'rock');
        expect(p.rules!.decade, 1990);
        expect(p.editable, isTrue);
      },
    );

    test('a smart playlist without rules cannot be edited', () {
      final p = PlaylistModel.tryParse({
        'id': 8,
        'name': 'Odd',
        'smart': true,
      })!;
      expect(p.editable, isFalse);
    });
  });
}
