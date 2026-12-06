import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/api/cover_variants.dart';

/// The widths the server makes (backend/internal/artwork VariantSteps). The
/// test keeps its own copy: if either side changes, this fails.
const _serverSteps = [256, 512, 768, 1024, 1536];

const _hash =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const _base = 'http://tempo.test:8081';

Uri _u(String s) => Uri.parse(s);

void main() {
  group('the ladder', () {
    test('is the one the server makes', () {
      expect(coverVariantSteps, _serverSteps);
    });

    test('starts at the stored thumbnail and ascends', () {
      expect(coverVariantSteps.first, 256);
      for (var i = 1; i < coverVariantSteps.length; i++) {
        expect(coverVariantSteps[i], greaterThan(coverVariantSteps[i - 1]));
      }
    });
  });

  group('coverVariantWidth', () {
    test('goes up to the first step that covers the pixels needed', () {
      // dp, dpr, px needed, step
      for (final (side, dpr, step) in [
        (44.0, 3.0, 256), // 132 px
        (52.0, 2.8125, 256), // 146 px
        (52.0, 4.0, 256), // 208 px
        (64.0, 4.0, 256), // exactly 256 px
        (150.0, 2.0, 512), // 300 px
        (150.0, 2.8125, 512), // 422 px
        (150.0, 3.5, 768), // 525 px
        (150.0, 4.0, 768), // 600 px
        (328.0, 2.0, 768), // 656 px
        (352.0, 2.8125, 1024), // 990 px, the hero on a Galaxy A15
        (328.0, 3.0, 1024), // 984 px
        (400.0, 3.5, 1536), // 1400 px
      ]) {
        expect(
          coverVariantWidth(side, dpr),
          step,
          reason: '$side dp at $dpr x needs ${(side * dpr).ceil()} px',
        );
      }
    });

    test(
      'is never below the pixels needed, and is the smallest that is not',
      () {
        const top = 1536;
        for (final dpr in [1.0, 1.5, 2.0, 2.2, 2.625, 2.8125, 3.0, 3.5, 4.0]) {
          for (var side = 1.0; side <= 520; side += 0.5) {
            final needed = (side * dpr);
            final got = coverVariantWidth(side, dpr);
            if (needed <= top) {
              expect(
                got,
                greaterThanOrEqualTo(needed - 1e-6),
                reason: '$side dp at $dpr x needs $needed px, got $got',
              );
              final below = coverVariantSteps.where((s) => s < got);
              if (below.isNotEmpty) {
                expect(
                  below.last,
                  lessThan(needed - 1e-6),
                  reason: '$side dp at $dpr x: a smaller step was enough',
                );
              }
            } else {
              expect(
                got,
                top,
                reason: 'above the top step the top step is used',
              );
            }
          }
        }
      },
    );

    test('rounding noise does not jump a step', () {
      expect(coverVariantWidth(64.00000000000001, 4), 256);
      expect(coverVariantWidth(0.1 * 2560, 1), 256);
    });

    test('a collapsed or unbounded size does not throw', () {
      expect(coverVariantWidth(0, 3), 256);
      expect(coverVariantWidth(-5, 3), 256);
      expect(coverVariantWidth(double.nan, 3), 256);
      expect(coverVariantWidth(100, double.nan), 256);
      expect(coverVariantWidth(double.infinity, 3), 1536);
    });
  });

  group('coverVariantUrl on a cover named by its hash', () {
    final thumb = '$_base/api/v1/art/$_hash?size=thumb';
    final full = '$_base/api/v1/art/$_hash?size=full';
    final bare = '$_base/api/v1/art/$_hash';

    test('a small display keeps the stored thumbnail', () {
      for (final url in [thumb, full, bare]) {
        expect(coverVariantUrl(url, 52, 2.8125), thumb, reason: url);
        expect(coverVariantUrl(url, 64, 4), thumb, reason: url);
      }
    });

    test('a display that needs more asks for the step that covers it', () {
      for (final url in [thumb, full, bare]) {
        expect(
          _u(coverVariantUrl(url, 150, 2.8125)),
          _u('$_base/api/v1/art/$_hash?w=512'),
          reason: url,
        );
        expect(
          _u(coverVariantUrl(url, 352, 2.8125)),
          _u('$_base/api/v1/art/$_hash?w=1024'),
          reason: url,
        );
      }
    });

    test('never carries both a size and a width', () {
      final u = _u(coverVariantUrl(full, 150, 3.5));
      expect(u.queryParameters.containsKey('size'), isFalse);
      expect(u.queryParameters, {'w': '768'});
    });

    test('keeps a path prefix in front of the api', () {
      expect(
        coverVariantUrl('http://h/tempo/api/v1/art/$_hash?size=thumb', 150, 2),
        'http://h/tempo/api/v1/art/$_hash?w=512',
      );
    });

    test('keeps other query parameters', () {
      final u = _u(coverVariantUrl('$bare?size=thumb&v=3', 150, 2));
      expect(u.queryParameters, {'v': '3', 'w': '512'});
    });

    test('the thumbnail url of the same cover is the 256 step', () {
      expect(coverThumbnailUrl(full), thumb);
      expect(coverThumbnailUrl('$bare?w=1024'), thumb);
      expect(coverThumbnailUrl(thumb), thumb);
    });
  });

  group('coverVariantUrl on a cover named by its track', () {
    test('a small display uses the thumbnail route', () {
      for (final url in [
        '$_base/tracks/7/art/thumbnail',
        '$_base/tracks/7/art',
        '$_base/api/v1/tracks/7/art',
      ]) {
        expect(
          coverVariantUrl(url, 52, 2.8125),
          url.contains('/api/v1/')
              ? '$_base/api/v1/tracks/7/art/thumbnail'
              : '$_base/tracks/7/art/thumbnail',
          reason: url,
        );
      }
    });

    test('a bigger display asks the art route for a width', () {
      expect(
        _u(coverVariantUrl('$_base/tracks/7/art/thumbnail', 150, 2.8125)),
        _u('$_base/tracks/7/art?w=512'),
      );
      expect(
        _u(coverVariantUrl('$_base/api/v1/tracks/7/art', 352, 2.8125)),
        _u('$_base/api/v1/tracks/7/art?w=1024'),
      );
    });

    test('the thumbnail url of the same cover', () {
      expect(
        coverThumbnailUrl('$_base/tracks/7/art?w=512'),
        '$_base/tracks/7/art/thumbnail',
      );
    });
  });

  group('coverVariantUrl leaves everything else alone', () {
    test('urls that are not covers', () {
      for (final url in [
        '',
        'http://x/a',
        'http://tempo.test/art/1',
        '$_base/api/v1/artist-photos/$_hash',
        '$_base/api/v1/art/not-a-hash?size=thumb',
        '$_base/api/v1/art/${_hash.toUpperCase()}',
        '$_base/tracks/abc/art',
        '$_base/tracks/7/stream',
        'not a url at all %',
      ]) {
        expect(coverVariantUrl(url, 150, 3), url, reason: url);
        expect(coverThumbnailUrl(url), url, reason: url);
      }
    });
  });

  group('a small variant can never stand in for a larger one', () {
    test('every step has its own url, so its own cache entry', () {
      final urls = <String>{};
      for (final step in coverVariantSteps) {
        // A side that needs exactly this step at 1x.
        final url = coverVariantUrl(
          '$_base/api/v1/art/$_hash?size=thumb',
          step.toDouble(),
          1,
        );
        expect(urls.add(url), isTrue, reason: 'step $step repeats a url');
      }
      expect(urls, hasLength(coverVariantSteps.length));
    });

    test('the thumbnail url is never the url of a larger step', () {
      final thumb = '$_base/api/v1/art/$_hash?size=thumb';
      for (final step in coverVariantSteps.skip(1)) {
        expect(
          coverVariantUrl(thumb, step.toDouble(), 1),
          isNot(coverThumbnailUrl(thumb)),
          reason: 'step $step',
        );
      }
    });

    test(
      'the same cover shown larger asks again, it is not served the small one',
      () {
        final bare = '$_base/api/v1/art/$_hash';
        final small = coverVariantUrl(bare, 52, 3);
        final large = coverVariantUrl(bare, 352, 3);
        expect(small, isNot(large));
      },
    );
  });
}
