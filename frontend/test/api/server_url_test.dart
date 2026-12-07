import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/api/media_urls.dart';
import 'package:tempo/src/api/server_url.dart';
import 'package:tempo/src/audio/stream_quality.dart';
import 'package:tempo/src/models/track.dart';

void main() {
  group('normalizeServerUrl', () {
    String norm(String input) => normalizeServerUrl(input).toString();

    test('adds http:// when the scheme is missing', () {
      expect(norm('192.168.1.10:8081'), 'http://192.168.1.10:8081');
    });

    test('trims surrounding spaces', () {
      expect(norm('  192.168.1.10:8081  '), 'http://192.168.1.10:8081');
      expect(norm('\thttp://tempo.lan:8081\n'), 'http://tempo.lan:8081');
    });

    test('removes trailing slashes', () {
      expect(norm('http://192.168.1.10:8081/'), 'http://192.168.1.10:8081');
      expect(norm('192.168.1.10:8081//'), 'http://192.168.1.10:8081');
    });

    test('keeps https and its default port', () {
      expect(norm('https://music.example.com'), 'https://music.example.com');
      expect(norm('https://music.example.com/'), 'https://music.example.com');
    });

    test('accepts a hostname with a port', () {
      expect(norm('tempo.local:8081'), 'http://tempo.local:8081');
      expect(norm('localhost:8081'), 'http://localhost:8081');
    });

    test('accepts a Tailscale IP with a port', () {
      expect(norm('100.80.35.106:8081'), 'http://100.80.35.106:8081');
    });

    test('accepts an IPv6 literal', () {
      expect(norm('[fd7a:115c::1]:8081'), 'http://[fd7a:115c::1]:8081');
    });

    test('keeps a sub-path for reverse proxies', () {
      expect(norm('https://example.com/tempo/'), 'https://example.com/tempo');
    });

    test('lowercases the scheme and host', () {
      expect(norm('HTTP://Tempo.LAN:8081'), 'http://tempo.lan:8081');
    });

    for (final garbage in [
      '',
      '   ',
      'not a url!!',
      'http://',
      '://host',
      'ftp://tempo.lan',
      'http://tempo.lan:99999',
      'http://tempo.lan:0',
      'http://tempo.lan:abc',
      'tempo lan:8081',
      'http://-bad-.example.com',
      'http://user:secret@tempo.lan',
      'http://tempo.lan:8081?x=1',
      'http://tempo.lan:8081#top',
      '!!!',
    ]) {
      test('rejects ${garbage.isEmpty ? 'an empty string' : '"$garbage"'}', () {
        expect(
          () => normalizeServerUrl(garbage),
          throwsA(isA<InvalidServerUrl>()),
        );
      });
    }

    test('the rejection message tells the user what to enter', () {
      try {
        normalizeServerUrl('not a url!!');
        fail('expected InvalidServerUrl');
      } on InvalidServerUrl catch (e) {
        expect(e.message, contains('192.168.1.10:8081'));
      }
    });
  });

  group('MediaUrls', () {
    test('builds stream, art and thumbnail URLs from the saved server', () {
      final urls = MediaUrls(Uri.parse('http://192.168.1.10:8081'));
      expect(
        urls.stream(7, quality: StreamQuality.original).toString(),
        'http://192.168.1.10:8081/tracks/7/stream?quality=original',
      );
      expect(urls.art(7).toString(), 'http://192.168.1.10:8081/tracks/7/art');
      expect(
        urls.thumbnail(7).toString(),
        'http://192.168.1.10:8081/tracks/7/art/thumbnail',
      );
    });

    group('a track with an art hash', () {
      final hash = 'ab12cd34' * 8;
      final urls = MediaUrls(Uri.parse('http://192.168.1.10:8081'));
      final named = TrackModel(
        id: 7,
        title: 't',
        artist: 'a',
        album: 'b',
        duration: 1,
        artHash: hash,
      );
      final unnamed = TrackModel(
        id: 7,
        title: 't',
        artist: 'a',
        album: 'b',
        duration: 1,
      );

      test('gets cover and thumbnail URLs named by the hash', () {
        expect(
          urls.artFor(named).toString(),
          'http://192.168.1.10:8081/api/v1/art/$hash?size=full',
        );
        expect(
          urls.thumbnailFor(named).toString(),
          'http://192.168.1.10:8081/api/v1/art/$hash?size=thumb',
        );
      });

      test('two tracks of one album share one URL', () {
        final other = TrackModel(
          id: 8,
          title: 'u',
          artist: 'a',
          album: 'b',
          duration: 1,
          artHash: hash,
        );
        expect(urls.thumbnailFor(other), urls.thumbnailFor(named));
        expect(urls.artFor(other), urls.artFor(named));
      });

      test('falls back to the per-track routes without a hash', () {
        expect(
          urls.artFor(unnamed).toString(),
          'http://192.168.1.10:8081/tracks/7/art',
        );
        expect(
          urls.thumbnailFor(unnamed).toString(),
          'http://192.168.1.10:8081/tracks/7/art/thumbnail',
        );
      });

      test('keeps the server path prefix', () {
        final under = MediaUrls(Uri.parse('https://example.com/tempo'));
        expect(
          under.thumbnailFor(named).toString(),
          'https://example.com/tempo/api/v1/art/$hash?size=thumb',
        );
      });
    });

    test('builds the artist photo URL under /api/v1', () {
      final hash = 'ab12cd34' * 8;
      expect(
        MediaUrls(
          Uri.parse('http://192.168.1.10:8081'),
        ).artistPhoto(hash).toString(),
        'http://192.168.1.10:8081/api/v1/artist-photos/$hash',
      );
      expect(
        MediaUrls(
          Uri.parse('https://example.com/tempo'),
        ).artistPhoto(hash).toString(),
        'https://example.com/tempo/api/v1/artist-photos/$hash',
      );
    });

    test('keeps a sub-path base', () {
      final urls = MediaUrls(Uri.parse('https://example.com/tempo'));
      expect(
        urls.stream(3, quality: StreamQuality.medium).toString(),
        'https://example.com/tempo/tracks/3/stream?quality=medium',
      );
    });

    test('every quality is sent as its query value', () {
      final urls = MediaUrls(Uri.parse('http://tempo.test:8081'));
      for (final q in StreamQuality.values) {
        expect(urls.stream(1, quality: q).queryParameters, {
          'quality': q.apiValue,
        }, reason: q.name);
      }
    });

    test('a stream asks for Original unless told otherwise', () {
      final urls = MediaUrls(Uri.parse('http://tempo.test:8081'));
      expect(
        urls.stream(2).toString(),
        'http://tempo.test:8081/tracks/2/stream?quality=original',
      );
    });

    test('art URLs carry no quality', () {
      final urls = MediaUrls(Uri.parse('http://tempo.test:8081'));
      expect(urls.art(2).toString(), 'http://tempo.test:8081/tracks/2/art');
    });
  });
}
