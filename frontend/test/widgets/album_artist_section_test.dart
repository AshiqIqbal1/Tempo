import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/album_detail.dart';
import 'package:tempo/src/views/artist_detail.dart';
import 'package:tempo/src/widgets/album_artist_section.dart';
import 'package:tempo/src/widgets/artist_photo.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/section_header.dart';

import '../support/screen_harness.dart';

/// The "Under the songs" block of the Album page: the artist card and the
/// "More from" shelf, hidden when the artist has no other album.

final _hash = 'a1b2c3d4' * 8;

/// What the section reads from the server, with switches for the ways it can
/// fail or be slow.
class _Server {
  _Server({this.albums = const [], this.artists = const []});

  List<Map<String, dynamic>> albums;
  List<Map<String, dynamic>> artists;
  bool failAlbums = false;
  bool failArtists = false;
  Completer<void>? albumsGate;
  final requests = <Uri>[];

  Future<http.Response> call(http.Request req) async {
    requests.add(req.url);
    switch (req.url.path) {
      case '/albums':
        final gate = albumsGate;
        if (gate != null) await gate.future;
        if (failAlbums) return http.Response('server error', 500);
        return jsonResponse(albums);
      case '/artists':
        if (failArtists) return http.Response('server error', 500);
        return jsonResponse(artists);
      case '/artists/tracks':
        return jsonResponse(manyTracks(2));
      case '/albums/tracks':
        return jsonResponse(manyTracks(2));
    }
    return http.Response('not found', 404);
  }
}

Map<String, dynamic> _album(
  String title,
  String artist, {
  int year = 0,
  int tracks = 5,
  int? firstTrack,
}) => {
  'album': title,
  'artist': artist,
  'track_count': tracks,
  'year': year,
  'first_track_id': firstTrack,
};

/// This album ("Kadal") and the rest of a library around it. Four other
/// albums belong to the lead artist, under four spellings of the tag.
List<Map<String, dynamic>> _kadalLibrary() => [
  _album('Kadal', 'A. R. Rahman', year: 2013, tracks: 8, firstTrack: 1),
  _album('Tamasha', 'A. R. Rahman', year: 2015, tracks: 9, firstTrack: 2),
  _album(
    'Guru',
    'A. R. Rahman / Haricharan',
    year: 2006,
    tracks: 7,
    firstTrack: 3,
  ),
  _album(
    'Ponniyin Selvan',
    'a. r.  rahman feat. Chorus',
    year: 2019,
    tracks: 6,
    firstTrack: 4,
  ),
  _album('Raavanan', 'A. R. Rahman', tracks: 10, firstTrack: 5),
  // Same title, another artist: not this album, and not Rahman's either.
  _album('Kadal', 'Someone Else', year: 2010, firstTrack: 6),
  _album('Master', 'Anirudh', year: 2021, firstTrack: 7),
  // Starts with the same words, but is another artist.
  _album('Tribute', 'A. R. Rahman Tribute Band', year: 2018, firstTrack: 8),
];

const _cardKey = Key('album-artist-card');
Finder get _card => find.byKey(_cardKey);
Finder get _shelf => find.byKey(const Key('album-more-shelf'));
Finder _item(int i) => find.byKey(Key('album-more-$i'));
Finder get _seeAll => find.widgetWithText(TextButton, 'See all');

/// The titles on the shelf, left to right.
List<String> _shelfTitles(WidgetTester tester) {
  final titles = <String>[];
  for (var i = 0; _item(i).evaluate().isNotEmpty; i++) {
    final text = find.descendant(of: _item(i), matching: find.byType(Text));
    titles.add(tester.widgetList<Text>(text).first.data!);
  }
  return titles;
}

Future<void> _show(
  WidgetTester tester, {
  String album = 'Kadal',
  String artist = 'A. R. Rahman',
  double textScale = 1.0,
}) async {
  setPhone(tester, width: 390, textScale: textScale);
  await tester.pumpWidget(
    host(
      Scaffold(
        body: SingleChildScrollView(
          child: AlbumArtistSection(album: album, artist: artist),
        ),
      ),
    ),
  );
  await settleScreen(tester);
}

/// Scrolls [finder] into view if it is off the shelf's edge, then taps it.
Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await settleScreen(tester, rounds: 10);
}

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  void sectionTest(
    String name,
    _Server server,
    Future<void> Function(WidgetTester tester) body,
  ) {
    clientTestWidgets(name, body, respond: server.call);
  }

  group('leadArtist', () {
    test('takes the text before the first slash', () {
      expect(leadArtist('A. R. Rahman / Haricharan'), 'A. R. Rahman');
      expect(leadArtist('Björk/Guest'), 'Björk');
      expect(leadArtist('A / B / C'), 'A');
    });

    test('takes the text before feat., ft. and featuring', () {
      expect(leadArtist('Adele feat. Someone'), 'Adele');
      expect(leadArtist('Adele ft. Someone'), 'Adele');
      expect(leadArtist('Adele featuring Someone'), 'Adele');
      expect(leadArtist('Adele feat. A / B'), 'Adele');
    });

    test('ignores case in the words', () {
      expect(leadArtist('Adele FEAT. Someone'), 'Adele');
      expect(leadArtist('Adele Ft. Someone'), 'Adele');
      expect(leadArtist('Adele Featuring Someone'), 'Adele');
    });

    test('does not split a name that only contains the word', () {
      expect(leadArtist('Little Feat'), 'Little Feat');
      expect(leadArtist('Little Feat and Friends'), 'Little Feat and Friends');
      expect(leadArtist('Adele feat.Someone'), 'Adele feat.Someone');
      expect(leadArtist('Featuring Nobody'), 'Featuring Nobody');
    });

    test('keeps the whole tag when the first piece is empty', () {
      expect(leadArtist('/ Guest'), '/ Guest');
      expect(leadArtist(' / '), '/');
      expect(leadArtist('/'), '/');
    });

    test('trims the tag and the piece', () {
      expect(leadArtist('  Adele  '), 'Adele');
      expect(leadArtist('  Adele   /   Guest  '), 'Adele');
      expect(leadArtist('Adele \t feat. \t Guest'), 'Adele');
      expect(leadArtist(''), '');
      expect(leadArtist('   '), '');
    });
  });

  group('what shows', () {
    sectionTest(
      'the artist card, the header and the shelf, newest first',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);

        expect(
          find.descendant(of: _card, matching: find.text('A. R. Rahman')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: _card, matching: find.text('See all albums')),
          findsOneWidget,
        );
        expect(find.text('More from A. R. Rahman'), findsOneWidget);
        expect(_seeAll, findsOneWidget);
        expect(find.byType(SectionHeader), findsOneWidget);
        expect(_shelf, findsOneWidget);

        // Newest first, the one without a year last. This album is not on
        // the shelf, nor is the other artist's "Kadal".
        expect(_shelfTitles(tester), [
          'Ponniyin Selvan',
          'Tamasha',
          'Guru',
          'Raavanan',
        ]);
        expect(find.text('Kadal'), findsNothing);
        expect(find.text('Master'), findsNothing);
        expect(find.text('Tribute'), findsNothing);
        expect(_item(4), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    sectionTest(
      'each item shows its year, and none when the year is unknown',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);
        List<String> texts(int i) => [
          for (final t in tester.widgetList<Text>(
            find.descendant(of: _item(i), matching: find.byType(Text)),
          ))
            t.data!,
        ];
        expect(texts(0), ['Ponniyin Selvan', '2019']);
        expect(texts(1), ['Tamasha', '2015']);
        expect(texts(2), ['Guru', '2006']);
        expect(texts(3), ['Raavanan']);
      },
    );

    sectionTest(
      'a slash tag on the page still finds the lead artist\'s albums',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester, album: 'Guru', artist: 'A. R. Rahman / Haricharan');

        expect(
          find.descendant(of: _card, matching: find.text('A. R. Rahman')),
          findsOneWidget,
        );
        expect(find.text('More from A. R. Rahman'), findsOneWidget);
        // The page's own album is out (same title and same tag), the album
        // with another spelling of the tag is in, and Kadal is in.
        expect(_shelfTitles(tester), [
          'Ponniyin Selvan',
          'Tamasha',
          'Kadal',
          'Raavanan',
        ]);
      },
    );

    sectionTest(
      'a feat. tag on the page matches too',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester, album: 'Kadal', artist: 'A. R. Rahman feat. Zed');
        expect(find.text('More from A. R. Rahman'), findsOneWidget);
        // Nothing has this exact tag, so every Rahman album shows.
        expect(_shelfTitles(tester), [
          'Ponniyin Selvan',
          'Tamasha',
          'Kadal',
          'Guru',
          'Raavanan',
        ]);
      },
    );

    sectionTest(
      'albums of the same year are ordered by title, ignoring case',
      _Server(
        albums: [
          _album('Kadal', 'A. R. Rahman', year: 2013),
          _album('b side', 'A. R. Rahman', year: 2015),
          _album('C side', 'A. R. Rahman', year: 2015),
          _album('A side', 'A. R. Rahman', year: 2015),
          _album('z unknown', 'A. R. Rahman'),
          _album('a unknown', 'A. R. Rahman'),
        ],
      ),
      (tester) async {
        await _show(tester);
        expect(_shelfTitles(tester), [
          'A side',
          'b side',
          'C side',
          'a unknown',
          'z unknown',
        ]);
      },
    );

    sectionTest(
      'the shelf holds at most 20 albums, the newest',
      _Server(
        albums: [
          _album('Kadal', 'A. R. Rahman', year: 2013),
          for (var y = 2000; y < 2025; y++)
            _album('Album $y', 'A. R. Rahman', year: y),
        ],
      ),
      (tester) async {
        await _show(tester);
        final titles = _shelfTitles(tester);
        expect(titles, hasLength(20));
        expect(titles.first, 'Album 2024');
        expect(titles.last, 'Album 2005');
      },
    );
  });

  group('when there is nothing to show', () {
    void expectHidden(WidgetTester tester) {
      expect(_card, findsNothing);
      expect(_shelf, findsNothing);
      expect(find.byType(SectionHeader), findsNothing);
      expect(find.text('More from A. R. Rahman'), findsNothing);
      expect(find.text('See all'), findsNothing);
      expect(tester.getSize(find.byType(AlbumArtistSection)).height, 0);
      expect(tester.takeException(), isNull);
    }

    sectionTest(
      'an artist with no other album hides the card and the shelf',
      _Server(
        albums: [
          _album('Kadal', 'A. R. Rahman', year: 2013, firstTrack: 1),
          _album('Kadal', 'Someone Else', year: 2010, firstTrack: 2),
          _album('Master', 'Anirudh', year: 2021, firstTrack: 3),
          _album('Tribute', 'A. R. Rahman Tribute Band', firstTrack: 4),
        ],
        artists: [
          {'artist': 'A. R. Rahman', 'track_count': 8},
        ],
      ),
      (tester) async {
        await _show(tester);
        expectHidden(tester);
      },
    );

    sectionTest('an empty library hides both', _Server(), (tester) async {
      await _show(tester);
      expectHidden(tester);
    });

    sectionTest(
      'a failing album list hides both and does not throw',
      _Server(albums: _kadalLibrary())..failAlbums = true,
      (tester) async {
        await _show(tester);
        expectHidden(tester);
      },
    );

    final slow = _Server(albums: _kadalLibrary())
      ..albumsGate = Completer<void>();
    sectionTest('nothing shows while the albums load, then both do', slow, (
      tester,
    ) async {
      await _show(tester);
      expectHidden(tester);

      slow.albumsGate!.complete();
      await settleScreen(tester);
      expect(_card, findsOneWidget);
      expect(_shelf, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    sectionTest(
      'an artist tag with nothing in it shows nothing',
      _Server(albums: [_album('Kadal', ' ', year: 2013), _album('X', '  ')]),
      (tester) async {
        await _show(tester, artist: ' ');
        expect(_card, findsNothing);
        expect(_shelf, findsNothing);
      },
    );
  });

  group('the artist card', () {
    sectionTest(
      'is laid out as the board has it',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);
        final section = tester.getTopLeft(find.byType(AlbumArtistSection));
        final card = tester.getRect(_card);
        expect(card.left, 16, reason: 'gutter');
        expect(card.width, 390 - 32, reason: 'gutter on both sides');
        expect(card.top - section.dy, 24, reason: '24 above the card');
        expect(card.height, 80, reason: 'padding 12 round a 56 photo');

        final photo = tester.getRect(find.byType(ArtistPhoto));
        expect(photo.size, const Size.square(56));
        expect(photo.left - card.left, 12, reason: 'card padding');
        final name = tester.getTopLeft(
          find.descendant(of: _card, matching: find.text('A. R. Rahman')),
        );
        expect(name.dx - photo.right, 16, reason: 'gap after the photo');

        final chevron = find.descendant(
          of: _card,
          matching: find.byIcon(Icons.chevron_right_rounded),
        );
        expect(tester.getSize(chevron), const Size.square(24));
        expect(card.right - tester.getRect(chevron).right, 12);
      },
    );

    sectionTest(
      'draws the name and the line under it from the theme',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);
        final colors = tester.element(_card).colors;
        final name = tester.widget<Text>(
          find.descendant(of: _card, matching: find.text('A. R. Rahman')),
        );
        expect(name.maxLines, 1);
        expect(name.overflow, TextOverflow.ellipsis);
        expect(name.style?.color, colors.text);
        expect(name.style?.fontSize, TempoTokens.type.cardTitle.fontSize);
        final line = tester.widget<Text>(
          find.descendant(of: _card, matching: find.text('See all albums')),
        );
        expect(line.style?.color, colors.textSecondary);
        expect(line.style?.fontSize, TempoTokens.type.bodySmall.fontSize);

        final surface = tester.widget<Material>(
          find.ancestor(of: _card, matching: find.byType(Material)).first,
        );
        expect(surface.color, colors.surface1);
        expect(surface.borderRadius, TempoTokens.radius.cardAll);
      },
    );

    sectionTest(
      'without a photo shows the cover of the newest other album in a circle',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);
        final photo = tester.widget<ArtistPhoto>(find.byType(ArtistPhoto));
        expect(photo.url, isNull);
        expect(photo.circle, isTrue);
        final cover = tester.widget<TempoCover>(
          find.descendant(of: _card, matching: find.byType(TempoCover)),
        );
        expect(cover.circle, isTrue);
        expect(cover.size, 56);
        // "Ponniyin Selvan" is the newest other album, its first track is 4.
        expect(cover.url, testMedia.thumbnail(4).toString());
      },
    );

    sectionTest(
      'with a photo asks for it, over that same cover',
      _Server(
        albums: _kadalLibrary(),
        artists: [
          {'artist': 'A. R. Rahman', 'track_count': 42, 'photo_hash': _hash},
        ],
      ),
      (tester) async {
        await _show(tester);
        final photo = tester.widget<ArtistPhoto>(find.byType(ArtistPhoto));
        expect(photo.url, '$testServer/api/v1/artist-photos/$_hash');
        expect(photo.size, 56);
        expect(
          find.descendant(
            of: _card,
            matching: find.byKey(const Key('artist-photo-image')),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('the shelf', () {
    sectionTest(
      'is laid out as the board has it',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);
        final first = tester.getRect(_item(0));
        expect(first.left, 16, reason: 'gutter');
        expect(first.width, 140);
        for (var i = 1; i < 4; i++) {
          final item = tester.getRect(_item(i));
          expect(item.width, 140);
          expect(item.left - tester.getRect(_item(i - 1)).right, 12);
          expect(item.top, first.top, reason: 'items start at the same line');
        }
        final cover = find.descendant(
          of: _item(0),
          matching: find.byType(TempoCover),
        );
        expect(tester.getSize(cover), const Size.square(140));
        expect(
          tester.widget<TempoCover>(cover).radius,
          TempoTokens.radius.cardAll,
        );
        // The title starts 8 below the cover.
        final title = find.descendant(
          of: _item(0),
          matching: find.text('Ponniyin Selvan'),
        );
        expect(tester.getTopLeft(title).dy - tester.getRect(cover).bottom, 8);
        expect(tester.widget<Text>(title).maxLines, 2);
        expect(tester.widget<Text>(title).overflow, TextOverflow.ellipsis);
      },
    );

    sectionTest(
      'scrolls sideways and nothing else is wider than the screen',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);
        expect(tester.getSize(_shelf).width, 390);
        final scroll = tester.widget<SingleChildScrollView>(_shelf);
        expect(scroll.scrollDirection, Axis.horizontal);
        expect(tester.getSize(_card).width, lessThanOrEqualTo(390 - 32));
        expect(tester.getSize(find.byType(AlbumArtistSection)).width, 390);
      },
    );

    sectionTest(
      'a cover with no first track shows the accent tile',
      _Server(
        albums: [
          _album('Kadal', 'A. R. Rahman', year: 2013, firstTrack: 1),
          _album('Tamasha', 'A. R. Rahman', year: 2015),
        ],
      ),
      (tester) async {
        await _show(tester);
        final cover = tester.widget<TempoCover>(
          find.descendant(of: _item(0), matching: find.byType(TempoCover)),
        );
        expect(cover.url, isNull);
        expect(
          find.descendant(
            of: _item(0),
            matching: find.byKey(const Key('cover-placeholder')),
          ),
          findsOneWidget,
        );
      },
    );

    sectionTest(
      'the header offers See all next to the artist\'s name',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);
        final header = tester.widget<SectionHeader>(find.byType(SectionHeader));
        expect(header.title, 'More from A. R. Rahman');
        expect(header.actionLabel, 'See all');
      },
    );
  });

  group('opening a page', () {
    sectionTest(
      'the card opens the artist with the count and the photo from the list',
      _Server(
        albums: _kadalLibrary(),
        artists: [
          {'artist': 'Master', 'track_count': 3},
          // The server names the artist differently cased: still the same.
          {'artist': 'A. R. RAHMAN', 'track_count': 42, 'photo_hash': _hash},
        ],
      ),
      (tester) async {
        await _show(tester);
        await _tap(tester, _card);

        final page = tester.widget<ArtistDetailView>(
          find.byType(ArtistDetailView),
        );
        expect(page.artist, 'A. R. Rahman');
        expect(page.trackCount, 42);
        expect(page.photoUrl, '$testServer/api/v1/artist-photos/$_hash');
        expect(find.byType(AlbumDetailView), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    sectionTest(
      'See all opens the same artist page',
      _Server(
        albums: _kadalLibrary(),
        artists: [
          {'artist': 'A. R. Rahman', 'track_count': 42, 'photo_hash': _hash},
        ],
      ),
      (tester) async {
        await _show(tester);
        await _tap(tester, _seeAll);

        final page = tester.widget<ArtistDetailView>(
          find.byType(ArtistDetailView),
        );
        expect(page.artist, 'A. R. Rahman');
        expect(page.trackCount, 42);
        expect(page.photoUrl, '$testServer/api/v1/artist-photos/$_hash');
        expect(tester.takeException(), isNull);
      },
    );

    sectionTest(
      'the card opens the lead artist when the page has a slash tag',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester, album: 'Guru', artist: 'A. R. Rahman / Haricharan');
        await _tap(tester, _card);
        expect(
          tester.widget<ArtistDetailView>(find.byType(ArtistDetailView)).artist,
          'A. R. Rahman',
        );
      },
    );

    sectionTest(
      'an artist without a photo opens with no photo address',
      _Server(
        albums: _kadalLibrary(),
        artists: [
          {'artist': 'A. R. Rahman', 'track_count': 42},
        ],
      ),
      (tester) async {
        await _show(tester);
        await _tap(tester, _card);
        final page = tester.widget<ArtistDetailView>(
          find.byType(ArtistDetailView),
        );
        expect(page.photoUrl, isNull);
        expect(page.trackCount, 42);
      },
    );

    sectionTest(
      'with no artist list the count is the albums, this one included',
      _Server(albums: _kadalLibrary())..failArtists = true,
      (tester) async {
        await _show(tester);
        // The card still shows, with the cover for a photo.
        expect(_card, findsOneWidget);
        expect(
          tester.widget<ArtistPhoto>(find.byType(ArtistPhoto)).url,
          isNull,
        );
        await _tap(tester, _card);
        final page = tester.widget<ArtistDetailView>(
          find.byType(ArtistDetailView),
        );
        // Tamasha 9, Guru 7, Ponniyin Selvan 6, Raavanan 10, and Kadal 8.
        expect(page.trackCount, 40);
        expect(page.photoUrl, isNull);
      },
    );

    sectionTest(
      'an artist missing from the list counts the same way',
      _Server(
        albums: _kadalLibrary(),
        artists: [
          {'artist': 'Master', 'track_count': 3},
        ],
      ),
      (tester) async {
        await _show(tester);
        await _tap(tester, _seeAll);
        expect(
          tester
              .widget<ArtistDetailView>(find.byType(ArtistDetailView))
              .trackCount,
          40,
        );
      },
    );

    sectionTest(
      'with this album missing from the list the count is the others',
      _Server(
        albums: [
          _album('Tamasha', 'A. R. Rahman', year: 2015, tracks: 9),
          _album('Raavanan', 'A. R. Rahman', tracks: 10),
        ],
      ),
      (tester) async {
        await _show(tester, album: 'Not in the list');
        await _tap(tester, _card);
        // Nothing to add for this album: 9 + 10.
        expect(
          tester
              .widget<ArtistDetailView>(find.byType(ArtistDetailView))
              .trackCount,
          19,
        );
      },
    );

    sectionTest(
      'a shelf item opens that album as the server named it',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);
        await _tap(
          tester,
          find.descendant(of: _item(0), matching: find.byType(TempoCover)),
        );

        final page = tester.widget<AlbumDetailView>(
          find.byType(AlbumDetailView),
        );
        expect(page.album, 'Ponniyin Selvan');
        expect(page.artist, 'a. r.  rahman feat. Chorus');
        expect(page.year, 2019);
        expect(find.byType(ArtistDetailView), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    sectionTest(
      'each shelf item opens its own album',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);
        await _tap(tester, _item(2));
        final page = tester.widget<AlbumDetailView>(
          find.byType(AlbumDetailView),
        );
        expect(page.album, 'Guru');
        expect(page.artist, 'A. R. Rahman / Haricharan');
        expect(page.year, 2006);
      },
    );

    sectionTest(
      'an album with an unknown year opens with no year',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);
        await _tap(tester, _item(3));
        final page = tester.widget<AlbumDetailView>(
          find.byType(AlbumDetailView),
        );
        expect(page.album, 'Raavanan');
        expect(page.year, isNull);
      },
    );
  });

  group('touch and reading', () {
    sectionTest(
      'every tap target is at least 44 by 44',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);
        for (final target in [
          _card,
          _seeAll,
          for (var i = 0; i < 4; i++) _item(i),
        ]) {
          final size = tester.getSize(target);
          expect(size.width, greaterThanOrEqualTo(44), reason: '$target');
          expect(size.height, greaterThanOrEqualTo(44), reason: '$target');
        }
      },
    );

    sectionTest(
      'the card and the items read out as buttons with a label',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        final handle = tester.ensureSemantics();
        await _show(tester);
        for (final label in [
          'Artist A. R. Rahman, see all albums',
          'Ponniyin Selvan, 2019',
          'Raavanan',
        ]) {
          expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
        }
        expect(
          tester.getSemantics(_card),
          matchesSemantics(
            label: 'Artist A. R. Rahman, see all albums',
            isButton: true,
            hasTapAction: true,
          ),
        );
        handle.dispose();
      },
    );

    sectionTest(
      'nothing overflows at twice the text size on a 390 wide phone',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester, textScale: 2.0);
        expect(tester.takeException(), isNull);
        expect(tester.getSize(find.byType(AlbumArtistSection)).width, 390);
        expect(tester.getRect(_card).right, lessThanOrEqualTo(390 - 16));
        // The shelf grows with the text instead of clipping it: a cover, a
        // gap, and a title and a year at twice their line height.
        expect(
          tester.getSize(_shelf).height,
          greaterThanOrEqualTo(140 + 8 + 2 * 22 + 2 * 18),
        );
        for (var i = 0; i < 4; i++) {
          expect(tester.getSize(_item(i)).width, 140);
        }
      },
    );

    sectionTest(
      'long names and titles wrap or cut at twice the text size',
      _Server(
        albums: [
          _album(
            Edge.longTitle,
            'The Extraordinarily Long Named Orchestra',
            year: 2013,
          ),
          _album(
            'Another ${Edge.longTitle}',
            'The Extraordinarily Long Named Orchestra',
            year: 2020,
            firstTrack: 2,
          ),
          _album(
            'Short',
            'The Extraordinarily Long Named Orchestra',
            firstTrack: 3,
          ),
        ],
      ),
      (tester) async {
        await _show(
          tester,
          album: Edge.longTitle,
          artist: 'The Extraordinarily Long Named Orchestra',
          textScale: 2.0,
        );
        expect(_shelfTitles(tester), hasLength(2));
        expect(tester.takeException(), isNull);
        expect(tester.getRect(_card).right, lessThanOrEqualTo(390 - 16));
        expect(tester.getSize(find.byType(AlbumArtistSection)).width, 390);
      },
    );

    sectionTest(
      'the shelf is no taller at normal text size than its content needs',
      _Server(albums: _kadalLibrary()),
      (tester) async {
        await _show(tester);
        // A cover, 8, a title line of 22 and a year line of 18.
        expect(tester.getSize(_item(0)).height, 140 + 8 + 22 + 18);
        expect(tester.getSize(_item(3)).height, 140 + 8 + 22);
      },
    );
  });
}
