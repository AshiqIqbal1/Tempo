import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/models/library.dart';
import 'package:frontend/src/models/playlist.dart';
import 'package:frontend/src/models/track.dart';

void main() {
  group('TrackModel.tryParse', () {
    test('parses a full track', () {
      final t = TrackModel.tryParse({
        'id': 3,
        'title': 'Song',
        'artist': 'Band',
        'album': 'Record',
        'duration': 61.5,
        'path': '/music/song.mp3',
        'year': 2001,
      })!;
      expect(t.id, 3);
      expect(t.title, 'Song');
      expect(t.artist, 'Band');
      expect(t.album, 'Record');
      expect(t.durationValue, const Duration(milliseconds: 61500));
    });

    test('accepts an integer duration', () {
      final t = TrackModel.tryParse({'id': 3, 'duration': 200})!;
      expect(t.duration, 200.0);
      expect(t.durationValue, const Duration(seconds: 200));
    });

    test('missing fields fall back to defaults', () {
      final t = TrackModel.tryParse({'id': 3})!;
      expect(t.title, 'Unknown Title');
      expect(t.artist, 'Unknown Artist');
      expect(t.album, 'Unknown Album');
      expect(t.duration, 0);
    });

    test('null and wrong-typed fields fall back to defaults', () {
      final t = TrackModel.tryParse({
        'id': 3,
        'title': null,
        'artist': 42,
        'album': '',
        'duration': 'long',
      })!;
      expect(t.title, 'Unknown Title');
      expect(t.artist, 'Unknown Artist');
      expect(t.album, 'Unknown Album');
      expect(t.duration, 0);
    });

    test('a track without a usable id is dropped', () {
      expect(TrackModel.tryParse({'title': 'x'}), isNull);
      expect(TrackModel.tryParse({'id': 'seven'}), isNull);
      expect(TrackModel.tryParse({'id': null}), isNull);
    });

    test('does not need the server path', () {
      expect(TrackModel.tryParse({'id': 1, 'title': 'No path'}), isNotNull);
    });
  });

  group('PlaylistModel.tryParse', () {
    test('parses a playlist', () {
      final p = PlaylistModel.tryParse({
        'id': 1,
        'name': 'Mix',
        'track_count': 4,
      })!;
      expect(p.name, 'Mix');
      expect(p.trackCount, 4);
    });

    test('missing name and count fall back to defaults', () {
      final p = PlaylistModel.tryParse({'id': 1})!;
      expect(p.name, 'Untitled playlist');
      expect(p.trackCount, 0);
    });

    test('a playlist without an id is dropped', () {
      expect(PlaylistModel.tryParse({'name': 'Mix'}), isNull);
    });
  });

  group('ArtistSummary.tryParse', () {
    test('parses an artist', () {
      final a = ArtistSummary.tryParse({'artist': 'Band', 'track_count': 12})!;
      expect(a.name, 'Band');
      expect(a.trackCount, 12);
    });

    test('missing fields fall back to defaults', () {
      final a = ArtistSummary.tryParse({})!;
      expect(a.name, 'Unknown Artist');
      expect(a.trackCount, 0);
    });
  });

  group('AlbumSummary.tryParse', () {
    test('parses an album', () {
      final a = AlbumSummary.tryParse({
        'album': 'Record',
        'artist': 'Band',
        'track_count': 10,
        'year': 1999,
        'first_track_id': 5,
      })!;
      expect(a.title, 'Record');
      expect(a.artist, 'Band');
      expect(a.trackCount, 10);
      expect(a.firstTrackId, 5);
    });

    test('missing fields fall back to defaults', () {
      final a = AlbumSummary.tryParse({})!;
      expect(a.title, 'Unknown Album');
      expect(a.artist, 'Unknown Artist');
      expect(a.trackCount, 0);
      expect(a.firstTrackId, isNull);
    });
  });
}
