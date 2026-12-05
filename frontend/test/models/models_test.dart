import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/models/artist_photos.dart';
import 'package:tempo/src/models/library.dart';
import 'package:tempo/src/models/playlist.dart';
import 'package:tempo/src/models/track.dart';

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

    group('art_hash', () {
      final hash = 'ab12cd34' * 8;

      test('is kept when it is a SHA-256 in lower-case hex', () {
        expect(TrackModel.tryParse({'id': 1, 'art_hash': hash})!.artHash, hash);
      });

      test('is null for a track without a cover or from an older server', () {
        expect(TrackModel.tryParse({'id': 1})!.artHash, isNull);
        expect(TrackModel.tryParse({'id': 1, 'art_hash': ''})!.artHash, isNull);
        expect(
          TrackModel.tryParse({'id': 1, 'art_hash': null})!.artHash,
          isNull,
        );
      });

      test('is dropped when it could not be a path segment of a url', () {
        for (final bad in [
          'short',
          hash.toUpperCase(),
          '../$hash',
          '$hash/x',
          '${hash}0',
          12345,
        ]) {
          expect(
            TrackModel.tryParse({'id': 1, 'art_hash': bad})!.artHash,
            isNull,
            reason: '$bad',
          );
        }
      });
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
      expect(a.photoHash, isNull);
    });

    test('reads the photo hash the server sent', () {
      final hash = 'a1b2c3d4' * 8;
      final a = ArtistSummary.tryParse({
        'artist': 'Band',
        'track_count': 12,
        'photo_hash': hash,
      })!;
      expect(a.photoHash, hash);
    });

    test('a photo hash that is not a SHA-256 is ignored', () {
      // The hash becomes a path segment of a url, so only 64 lower-case hex
      // digits are believed.
      for (final bad in <Object?>[
        '',
        'abc',
        '../../etc/passwd',
        'A1B2C3D4' * 8,
        'g1b2c3d4' * 8,
        '${'a1b2c3d4' * 8}0',
        42,
        null,
        ['a1b2c3d4' * 8],
      ]) {
        final a = ArtistSummary.tryParse({'artist': 'Band', 'photo_hash': bad});
        expect(a!.photoHash, isNull, reason: '$bad');
      }
    });
  });

  group('ArtistPhotosStatus.tryParse', () {
    test('reads the setting and the counts', () {
      final s = ArtistPhotosStatus.tryParse({
        'enabled': true,
        'state': 'running',
        'artists': 120,
        'found': 80,
        'missing': 15,
        'pending': 25,
        'last_run_at': null,
        'last_error': 'the photo service is not answering',
      })!;
      expect(s.enabled, isTrue);
      expect(s.running, isTrue);
      expect((s.artists, s.found, s.missing, s.pending), (120, 80, 15, 25));
      expect(s.lastError, 'the photo service is not answering');
    });

    test('an odd reply never turns the setting on', () {
      for (final odd in <Object?>[
        <String, dynamic>{},
        {'enabled': 'true'},
        {'enabled': 1},
        {'enabled': null},
      ]) {
        expect(
          ArtistPhotosStatus.tryParse(odd)!.enabled,
          isFalse,
          reason: '$odd',
        );
      }
      expect(ArtistPhotosStatus.tryParse('on'), isNull);
      expect(ArtistPhotosStatus.tryParse(null), isNull);
    });

    test('the summary says what is happening', () {
      expect(
        const ArtistPhotosStatus(enabled: false).summary,
        'Off. Artist names stay on your server.',
      );
      expect(
        const ArtistPhotosStatus(enabled: true).summary,
        'On. No artists to look up yet.',
      );
      expect(
        const ArtistPhotosStatus(
          enabled: true,
          artists: 10,
          found: 4,
          running: true,
        ).summary,
        'Looking up photos. 4 of 10 artists have a photo so far.',
      );
      expect(
        const ArtistPhotosStatus(enabled: true, artists: 10, found: 7).summary,
        '7 of 10 artists have a photo',
      );
      expect(
        const ArtistPhotosStatus(
          enabled: true,
          artists: 10,
          found: 2,
          lastError: 'the photo service is not answering',
        ).summary,
        '2 of 10 artists have a photo. Stopped early: the photo service is not answering',
      );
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
