import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/auth/session.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/artist_detail.dart';
import 'package:tempo/src/views/library.dart';
import 'package:tempo/src/views/settings.dart';
import 'package:tempo/src/widgets/artist_photo.dart';
import 'package:tempo/src/widgets/cover.dart';

import '../support/library_server.dart';
import '../support/screen_harness.dart';

/// Artist photos in the app: the artist circles of the Library, the Artists
/// page, the artist page header, and the admin's switch in Settings.

final _hashA = 'a1b2c3d4' * 8;
String _photoUrl(String hash) => '$testServer/api/v1/artist-photos/$hash';

/// The addresses the screen asked the cover images for.
class _Asked {
  final urls = <String>[];

  /// The photo addresses, which are not album covers.
  List<String> get photos =>
      urls.where((u) => u.contains('/api/v1/artist-photos/')).toList();

  ImageProvider resolve(String url) {
    urls.add(url);
    return TestCovers.resolve(url);
  }
}

Widget _recording(_Asked asked, Widget child) =>
    CoverImages(resolver: asked.resolve, child: child);

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  group('the Library', () {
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

    Future<void> open(WidgetTester tester, Widget home, _Asked asked) async {
      setPhone(tester);
      await tester.pumpWidget(host(_recording(asked, home)));
      await settleScreen(tester);
    }

    Finder photoIn(Finder within) => find.descendant(
      of: within,
      matching: find.byKey(const Key('artist-photo-image')),
    );

    libraryTest('an artist with a photo shows it in its circle', (
      tester,
      server,
    ) async {
      server.artists = [
        {'artist': 'Mira Sol', 'track_count': 9, 'photo_hash': _hashA},
        {'artist': 'No Photo', 'track_count': 7},
      ];
      final asked = _Asked();
      await open(tester, const Library(), asked);

      final circle = find.byKey(const Key('artist-circle-Mira Sol'));
      expect(photoIn(circle), findsOneWidget);
      expect(
        find.descendant(of: circle, matching: find.byType(RawImage)),
        findsOneWidget,
      );
      // The Browse shelf's Artists card draws the same photo, so the address
      // is asked for by both, and by nothing else.
      expect(asked.photos.toSet(), {_photoUrl(_hashA)});
      expect(
        tester.getSize(
          find.descendant(of: circle, matching: find.byType(ArtistPhoto)),
        ),
        const Size(72, 72),
      );
    });

    libraryTest('an artist without a photo keeps the circle it always had', (
      tester,
      server,
    ) async {
      server.artists = [
        {'artist': 'Mira Sol', 'track_count': 9, 'photo_hash': _hashA},
        {'artist': 'No Photo', 'track_count': 7},
      ];
      final asked = _Asked();
      await open(tester, const Library(), asked);

      final circle = find.byKey(const Key('artist-circle-No Photo'));
      expect(photoIn(circle), findsNothing);
      expect(
        find.descendant(
          of: circle,
          matching: find.byKey(const Key('cover-placeholder')),
        ),
        findsOneWidget,
        reason: 'the accent tile with its note',
      );
      expect(
        find.descendant(of: circle, matching: find.byType(RawImage)),
        findsNothing,
      );
      expect(asked.photos, isNot(contains(contains('No Photo'))));
    });

    libraryTest('a server that sends no photos at all asks for none', (
      tester,
      server,
    ) async {
      server.artists = libraryArtists(3);
      final asked = _Asked();
      await open(tester, const Library(), asked);
      expect(find.byKey(const Key('artist-photo-image')), findsNothing);
      expect(asked.photos, isEmpty);
    });

    libraryTest('a photo that fails to load leaves the circle as it was', (
      tester,
      server,
    ) async {
      server.artists = [
        {'artist': 'Mira Sol', 'track_count': 9, 'photo_hash': _hashA},
      ];
      setPhone(tester);
      await tester.pumpWidget(
        host(
          CoverImages(
            resolver: (url) => url.contains('/artist-photos/')
                ? TestCovers.resolve('http://x/missing')
                : TestCovers.resolve(url),
            child: const Library(),
          ),
        ),
      );
      await settleScreen(tester);
      final circle = find.byKey(const Key('artist-circle-Mira Sol'));
      expect(
        find.descendant(of: circle, matching: find.byType(RawImage)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: circle,
          matching: find.byKey(const Key('cover-placeholder')),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    libraryTest('the Artists page shows photos in the rows that have one', (
      tester,
      server,
    ) async {
      server.artists = [
        {'artist': 'Mira Sol', 'track_count': 9, 'photo_hash': _hashA},
        {'artist': 'No Photo', 'track_count': 7},
      ];
      final asked = _Asked();
      await open(tester, const ArtistBrowser(), asked);

      final withPhoto = find.byKey(const Key('artist-row-Mira Sol'));
      final without = find.byKey(const Key('artist-row-No Photo'));
      expect(photoIn(withPhoto), findsOneWidget);
      expect(
        tester.getSize(
          find.descendant(of: withPhoto, matching: find.byType(ArtistPhoto)),
        ),
        Size.square(TempoTokens.size.rowCover),
      );
      expect(photoIn(without), findsNothing);
      expect(
        find.descendant(
          of: without,
          matching: find.byIcon(Icons.person_rounded),
        ),
        findsOneWidget,
        reason: 'the person icon in its grey circle, as before',
      );
      expect(asked.photos, [_photoUrl(_hashA)]);
      // The row is the same height with or without a photo.
      expect(tester.getSize(withPhoto).height, tester.getSize(without).height);
    });

    libraryTest('opening an artist hands its photo to the artist page', (
      tester,
      server,
    ) async {
      server.artists = [
        {'artist': 'Mira Sol', 'track_count': 9, 'photo_hash': _hashA},
      ];
      final asked = _Asked();
      await open(tester, const ArtistBrowser(), asked);
      await tester.tap(find.byKey(const Key('artist-row-Mira Sol')));
      await settleScreen(tester);
      final page = tester.widget<ArtistDetailView>(
        find.byType(ArtistDetailView),
      );
      expect(page.photoUrl, _photoUrl(_hashA));
    });
  });

  group('the artist page header', () {
    Future<http.Response> respond(http.Request req) async {
      switch (req.url.path) {
        case '/artists/tracks':
          return jsonResponse([
            trackJson(1, album: 'Alpha', accent: '#3FD6D3'),
            trackJson(2, album: 'Beta', accent: '#FF7A64'),
            trackJson(3, album: 'Gamma', accent: '#7B3FD6'),
            trackJson(4, album: 'Gamma', accent: '#7B3FD6'),
          ]);
        case '/playlists':
          return jsonResponse([]);
      }
      return http.Response('not found', 404);
    }

    Future<void> openPage(
      WidgetTester tester,
      String? photoUrl,
      _Asked asked,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        host(
          _recording(
            asked,
            ArtistDetailView(
              artist: 'Mira Sol',
              trackCount: 4,
              photoUrl: photoUrl,
            ),
          ),
        ),
      );
      await settleScreen(tester);
    }

    clientTestWidgets(
      'the photo takes the middle and the albums tilt behind it',
      (tester) async {
        final asked = _Asked();
        await openPage(tester, _photoUrl(_hashA), asked);

        final centre = find.byKey(const Key('fan-cover-0'));
        expect(
          find.descendant(
            of: centre,
            matching: find.byKey(const Key('artist-photo-image')),
          ),
          findsOneWidget,
        );
        expect(asked.photos, [_photoUrl(_hashA)]);
        // Three slots as before; the first two albums fill the two behind.
        expect(find.byKey(const Key('fan-cover-1')), findsOneWidget);
        expect(find.byKey(const Key('fan-cover-2')), findsOneWidget);
        expect(find.byKey(const Key('fan-cover-3')), findsNothing);
        // The cover is asked for at the width it is shown at, so its address
        // carries a width (`?w=512`): compare the route, not the whole url.
        bool askedFor(String path) =>
            asked.urls.any((u) => Uri.parse(u).path == path);
        expect(
          askedFor('/tracks/1/art'),
          isTrue,
          reason:
              'the first album cover is still on the page, behind the photo',
        );
        expect(askedFor('/tracks/2/art'), isTrue);
        expect(tester.takeException(), isNull);
      },
      respond: respond,
    );

    clientTestWidgets('the header is the same size with and without a photo', (
      tester,
    ) async {
      await openPage(tester, null, _Asked());
      final without = tester.getSize(find.byKey(const Key('artist-fan')));
      final centreWithout = tester.getRect(
        find.byKey(const Key('fan-cover-0')),
      );
      imageCache.clear();
      await openPage(tester, _photoUrl(_hashA), _Asked());
      expect(tester.getSize(find.byKey(const Key('artist-fan'))), without);
      expect(
        tester.getRect(find.byKey(const Key('fan-cover-0'))),
        centreWithout,
      );
    }, respond: respond);

    clientTestWidgets('without a photo the page is the fan of covers it was', (
      tester,
    ) async {
      final asked = _Asked();
      await openPage(tester, null, asked);
      expect(find.byKey(const Key('artist-photo-image')), findsNothing);
      expect(asked.photos, isEmpty);
      for (var i = 0; i < 3; i++) {
        expect(find.byKey(Key('fan-cover-$i')), findsOneWidget);
      }
    }, respond: respond);

    clientTestWidgets('a photo that fails leaves the first album cover', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        host(
          CoverImages(
            resolver: (url) => url.contains('/artist-photos/')
                ? TestCovers.resolve('http://x/missing')
                : TestCovers.resolve(url),
            child: ArtistDetailView(
              artist: 'Mira Sol',
              trackCount: 4,
              photoUrl: _photoUrl(_hashA),
            ),
          ),
        ),
      );
      await settleScreen(tester);
      final centre = find.byKey(const Key('fan-cover-0'));
      expect(
        find.descendant(of: centre, matching: find.byType(RawImage)),
        findsOneWidget,
        reason: 'the album cover stands in',
      );
      expect(tester.takeException(), isNull);
    }, respond: respond);
  });

  group('Settings', () {
    Future<void> toggle(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('settings-switch-artist-photos')));
      await tester.pumpAndSettle();
    }

    bool switchIsOn(WidgetTester tester) => tester
        .widget<Switch>(find.byKey(const Key('settings-switch-artist-photos')))
        .value;

    _settingsTest(
      'an admin sees the switch, off, with what turning it on sends',
      (tester, server) async {
        expect(find.text('ARTIST PHOTOS'), findsOneWidget);
        expect(find.text('Fetch artist photos'), findsOneWidget);
        expect(
          find.text('Look artists up at Deezer. Off by default.'),
          findsOneWidget,
        );
        expect(switchIsOn(tester), isFalse);
        final note = tester.widget<Text>(
          find.byKey(const Key('settings-note-artist-photos')),
        );
        expect(note.data, contains('names of your artists'));
        expect(note.data, contains('Deezer'));
        expect(note.data, contains('outside service'));
        expect(
          find.byKey(const Key('settings-row-artist-photos-refresh')),
          findsNothing,
          reason: 'nothing to refresh while it is off',
        );
        expect(
          server.sent('PUT', '/api/v1/artist-photos'),
          isEmpty,
          reason: 'looking at the setting changes nothing',
        );
      },
    );

    _settingsTest(
      'a member sees no such setting and the app never asks for it',
      (tester, server) async {
        expect(find.text('ARTIST PHOTOS'), findsNothing);
        expect(
          find.byKey(const Key('settings-switch-artist-photos')),
          findsNothing,
        );
        expect(
          server.requests.where((r) => r.url.path.contains('artist-photos')),
          isEmpty,
        );
      },
      session: _member,
    );

    _settingsTest('signed out sees no such setting either', (
      tester,
      server,
    ) async {
      expect(find.text('ARTIST PHOTOS'), findsNothing);
      expect(
        server.requests.where((r) => r.url.path.contains('artist-photos')),
        isEmpty,
      );
    }, session: null);

    _settingsTest('turning it on asks first and says what is sent', (
      tester,
      server,
    ) async {
      await toggle(tester);
      expect(find.text('Fetch artist photos?'), findsOneWidget);
      expect(find.textContaining('Deezer, an outside service'), findsOneWidget);
      expect(find.textContaining('no song titles'), findsOneWidget);
      expect(
        server.sent('PUT', '/api/v1/artist-photos'),
        isEmpty,
        reason: 'nothing is sent before the answer',
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(server.sent('PUT', '/api/v1/artist-photos'), isEmpty);
      expect(switchIsOn(tester), isFalse);
    });

    _settingsTest('confirming turns it on, and a refresh row appears', (
      tester,
      server,
    ) async {
      await toggle(tester);
      await tester.tap(find.byKey(const Key('confirm-artist-photos')));
      await settleScreen(tester);

      final puts = server.sent('PUT', '/api/v1/artist-photos');
      expect(puts, hasLength(1));
      expect(jsonDecode(puts.single.body), {'enabled': true});
      expect(puts.single.headers['Authorization'], 'Bearer admin-token');
      expect(switchIsOn(tester), isTrue);
      expect(
        find.byKey(const Key('settings-row-artist-photos-refresh')),
        findsOneWidget,
      );
      expect(find.text('4 of 10 artists have a photo'), findsOneWidget);
      expect(find.textContaining('Pull to refresh the Library'), findsOne);
    });

    _settingsTest(
      'turning it off asks nothing and stops at once',
      (tester, server) async {
        expect(switchIsOn(tester), isTrue);
        await toggle(tester);
        expect(find.text('Fetch artist photos?'), findsNothing);
        final puts = server.sent('PUT', '/api/v1/artist-photos');
        expect(puts, hasLength(1));
        expect(jsonDecode(puts.single.body), {'enabled': false});
        expect(switchIsOn(tester), isFalse);
        expect(
          find.byKey(const Key('settings-row-artist-photos-refresh')),
          findsNothing,
        );
      },
      server: _PhotoServer(enabled: true),
    );

    _settingsTest('refresh asks the server and says so', (
      tester,
      server,
    ) async {
      await tester.tap(
        find.byKey(const Key('settings-row-artist-photos-refresh')),
      );
      await settleScreen(tester);
      expect(
        server.sent('POST', '/api/v1/artist-photos/refresh'),
        hasLength(1),
      );
      expect(find.textContaining('Pull to refresh the Library'), findsOne);
    }, server: _PhotoServer(enabled: true));

    _settingsTest(
      'a refresh that is already running says that',
      (tester, server) async {
        await tester.tap(
          find.byKey(const Key('settings-row-artist-photos-refresh')),
        );
        await settleScreen(tester);
        expect(find.text('Photos are already being looked up'), findsOneWidget);
      },
      server: _PhotoServer(
        enabled: true,
        refreshReply: jsonResponse({'status': 'already running'}),
      ),
    );

    _settingsTest(
      'the server saying no shows its message',
      (tester, server) async {
        await tester.tap(
          find.byKey(const Key('settings-row-artist-photos-refresh')),
        );
        await settleScreen(tester);
        expect(
          find.text('Turn artist photos on before refreshing them.'),
          findsOneWidget,
        );
      },
      server: _PhotoServer(
        enabled: true,
        refreshReply: jsonResponse({
          'error': {
            'code': 'artist_photos_off',
            'message': 'Turn artist photos on before refreshing them.',
          },
        }, 409),
      ),
    );

    _settingsTest(
      'a status that cannot be read leaves the switch alone',
      (tester, server) async {
        expect(find.text('Could not read this setting'), findsOneWidget);
        final toggle = tester.widget<Switch>(
          find.byKey(const Key('settings-switch-artist-photos')),
        );
        expect(toggle.onChanged, isNull);
        expect(toggle.value, isFalse);
        await tester.tap(
          find.byKey(const Key('settings-switch-artist-photos')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(find.text('Fetch artist photos?'), findsNothing);
        expect(server.sent('PUT', '/api/v1/artist-photos'), isEmpty);
      },
      server: _PhotoServer(statusFails: true),
    );
  });
}

const _admin = Session(token: 'admin-token', username: 'alice', role: 'admin');
const _member = Session(token: 'member-token', username: 'sam', role: 'user');

/// The Tempo server as Settings sees it: the artist photo setting and the
/// routes to read, change and refresh it. It records every request.
class _PhotoServer {
  _PhotoServer({
    this.enabled = false,
    this.statusFails = false,
    this.refreshReply,
  });

  bool enabled;
  final bool statusFails;
  final http.Response? refreshReply;
  final requests = <http.Request>[];

  Map<String, dynamic> status() => {
    'enabled': enabled,
    'state': 'idle',
    'artists': 10,
    'found': enabled ? 4 : 0,
    'missing': 0,
    'pending': enabled ? 6 : 10,
    'last_run_at': null,
    'last_error': null,
  };

  Future<http.Response> call(http.Request req) async {
    requests.add(req);
    switch ((req.method, req.url.path)) {
      case ('GET', '/api/v1/artist-photos'):
        return statusFails ? http.Response('{}', 500) : jsonResponse(status());
      case ('PUT', '/api/v1/artist-photos'):
        enabled = (jsonDecode(req.body) as Map)['enabled'] == true;
        return jsonResponse(status());
      case ('POST', '/api/v1/artist-photos/refresh'):
        return refreshReply ??
            jsonResponse({...status(), 'status': 'refresh started'});
    }
    return http.Response('{}', 200);
  }

  List<http.Request> sent(String method, String path) =>
      requests.where((r) => r.method == method && r.url.path == path).toList();
}

/// A Settings screen over a [_PhotoServer], opened as [session] (an admin
/// unless it says otherwise, or nobody for null).
void _settingsTest(
  String name,
  Future<void> Function(WidgetTester tester, _PhotoServer server) body, {
  Session? session = _admin,
  _PhotoServer? server,
}) {
  final s = server ?? _PhotoServer();
  clientTestWidgets(name, (tester) async {
    SharedPreferences.setMockInitialValues({});
    setPhone(tester, height: 1200);
    await tester.pumpWidget(
      host(
        const Scaffold(body: SettingsView()),
        overrides: [
          if (session != null)
            initialSessionProvider.overrideWithValue(session),
        ],
      ),
    );
    await settleScreen(tester);
    await body(tester, s);
  }, respond: s.call);
}
