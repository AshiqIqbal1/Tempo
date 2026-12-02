import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/models/playlist.dart';
import 'package:frontend/src/models/track.dart';

void main() {
  group('TrackModel', () {
    final json = <String, dynamic>{
      'id': 42,
      'title': 'Song',
      'artist': 'Artist',
      'album': 'Album',
      'path': '/music/a.mp3',
      'duration': 183.5,
    };

    test('parses all fields from server JSON', () {
      final t = TrackModel.fromJson(json);
      expect(t.id, 42);
      expect(t.title, 'Song');
      expect(t.artist, 'Artist');
      expect(t.album, 'Album');
      expect(t.path, '/music/a.mp3');
      expect(t.duration, 183.5);
    });

    test('accepts an integer duration', () {
      final t = TrackModel.fromJson({...json, 'duration': 200});
      expect(t.duration, 200.0);
      expect(t.durationValue, const Duration(seconds: 200));
    });

    test('defaults a missing or null duration to zero', () {
      expect(TrackModel.fromJson({...json, 'duration': null}).duration, 0);
      final withoutDuration = {...json}..remove('duration');
      expect(TrackModel.fromJson(withoutDuration).durationValue, Duration.zero);
    });

    test('converts fractional seconds to milliseconds', () {
      expect(
        TrackModel.fromJson(json).durationValue,
        const Duration(milliseconds: 183500),
      );
    });

    test('builds stream, art and thumbnail URLs from the id', () {
      final t = TrackModel.fromJson(json);
      expect(t.streamUrl, '${TrackModel.baseUrl}/tracks/42/stream');
      expect(t.artUrl, '${TrackModel.baseUrl}/tracks/42/art');
      expect(t.thumbnailUrl, '${TrackModel.baseUrl}/tracks/42/art/thumbnail');
    });

    test('throws on a missing required field', () {
      final broken = {...json}..remove('title');
      expect(() => TrackModel.fromJson(broken), throwsA(isA<TypeError>()));
    });
  });

  group('PlaylistModel', () {
    test('parses id, name and track_count', () {
      final p = PlaylistModel.fromJson({
        'id': 7,
        'name': 'Road trip',
        'track_count': 12,
      });
      expect(p.id, 7);
      expect(p.name, 'Road trip');
      expect(p.trackCount, 12);
    });

    test('throws when track_count is missing', () {
      expect(
        () => PlaylistModel.fromJson({'id': 1, 'name': 'x'}),
        throwsA(isA<TypeError>()),
      );
    });
  });
}
