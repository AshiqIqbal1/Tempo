import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/views/library.dart';
import 'package:tempo/src/widgets/cover.dart';

import '../support/library_server.dart';
import '../support/screen_harness.dart';

/// Artist photos on the rebuilt Library page: the Artists row circles, and the
/// round collage on the first card of the Browse shelf. Both draw the photo
/// over the cover of the artist's first album, which is what shows without one.

/// A server photo hash: 64 lower-case hex digits, different for each [i].
String _hash(int i) => i.toRadixString(16).padLeft(2, '0') * 32;

Map<String, dynamic> _artist(String name, {int? photo}) => {
  'artist': name,
  'track_count': 9,
  if (photo != null) 'photo_hash': _hash(photo),
};

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  /// libraryAlbums gives Artist 2 the album whose first track is 1, and
  /// Artist 3 the one whose first track is 2; Artist 1 has no album.
  void libraryTest(
    String name,
    Future<void> Function(WidgetTester tester, LibraryServer server) body,
  ) {
    final server = LibraryServer(albums: libraryAlbums(2));
    clientTestWidgets(
      name,
      (tester) => body(tester, server),
      respond: server.call,
    );
  }

  /// Opens the Library tall enough to build every section. Photo requests
  /// whose url contains `missing` fail, as for a photo the server lost.
  Future<void> open(WidgetTester tester, {bool photosFail = false}) async {
    setPhone(tester, height: 2400);
    await tester.pumpWidget(
      host(
        photosFail
            ? CoverImages(
                resolver: (url) => url.contains('/artist-photos/')
                    ? TestCovers.resolve('http://x/missing')
                    : TestCovers.resolve(url),
                child: const Library(),
              )
            : const Library(),
      ),
    );
    await settleScreen(tester);
  }

  Finder photoIn(Finder within) => find.descendant(
    of: within,
    matching: find.byKey(const Key('artist-photo-image')),
  );

  Finder coversIn(Finder within) =>
      find.descendant(of: within, matching: find.byType(TempoCover));

  Finder circle(String name) => find.byKey(Key('artist-circle-$name'));
  final browseArtists = find.byKey(const Key('browse-artists'));

  libraryTest('an artist with a photo hash shows the photo in its circle', (
    tester,
    server,
  ) async {
    server.artists = [_artist('Artist 2', photo: 1), _artist('Artist 3')];
    await open(tester);

    expect(photoIn(circle('Artist 2')), findsOneWidget);
    expect(
      find.descendant(of: circle('Artist 2'), matching: find.byType(RawImage)),
      findsWidgets,
      reason: 'the photo decoded',
    );
    expect(tester.takeException(), isNull);
  });

  libraryTest('an artist without a hash shows only its album cover', (
    tester,
    server,
  ) async {
    server.artists = [_artist('Artist 2', photo: 1), _artist('Artist 3')];
    await open(tester);

    final plain = circle('Artist 3');
    expect(plain, findsOneWidget);
    expect(photoIn(plain), findsNothing);
    final cover = tester.widget<TempoCover>(coversIn(plain));
    expect(cover.circle, isTrue);
    expect(cover.url, endsWith('/tracks/2/art/thumbnail'));
  });

  libraryTest('the Browse Artists card has a photo per artist with a hash, '
      'in the first four', (tester, server) async {
    // Artist 3 has no photo; Artists 5 and 6 have one but are past four.
    server.artists = [
      for (var i = 1; i <= 6; i++)
        _artist('Artist $i', photo: i == 3 ? null : i),
    ];
    await open(tester);

    expect(browseArtists, findsOneWidget);
    expect(photoIn(browseArtists), findsNWidgets(3));
    expect(coversIn(browseArtists), findsNWidgets(4), reason: 'four circles');
    expect(tester.takeException(), isNull);
  });

  libraryTest('with no photo hashes the Browse Artists card is covers only', (
    tester,
    server,
  ) async {
    server.artists = [for (var i = 1; i <= 5; i++) _artist('Artist $i')];
    await open(tester);

    expect(photoIn(browseArtists), findsNothing);
    final covers = tester.widgetList<TempoCover>(coversIn(browseArtists));
    expect(covers, hasLength(4));
    expect(covers.every((c) => c.circle), isTrue);
    expect(find.byKey(const Key('artist-photo-image')), findsNothing);
  });

  libraryTest('a photo that fails to load keeps the cover, and the circle', (
    tester,
    server,
  ) async {
    server.artists = [_artist('Artist 2', photo: 1), _artist('Artist 3')];
    await open(tester, photosFail: true);

    expect(tester.takeException(), isNull);
    expect(circle('Artist 2'), findsOneWidget);
    final cover = tester.widget<TempoCover>(coversIn(circle('Artist 2')));
    expect(cover.url, endsWith('/tracks/1/art/thumbnail'));
    expect(
      find.descendant(of: circle('Artist 2'), matching: find.byType(RawImage)),
      findsOneWidget,
      reason: 'only the cover is drawn',
    );
    expect(
      find.descendant(of: browseArtists, matching: find.byType(RawImage)),
      findsNWidgets(2),
      reason: 'the covers of Artists 2 and 3 in the collage',
    );
  });

  libraryTest('the Artists card still opens the artist list', (
    tester,
    server,
  ) async {
    server.artists = [
      for (var i = 1; i <= 4; i++) _artist('Artist $i', photo: i),
    ];
    await open(tester);

    await tester.tap(browseArtists);
    await settleScreen(tester);
    expect(find.byType(ArtistBrowser), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
