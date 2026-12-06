import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/views/album_detail.dart';
import 'package:tempo/src/views/artist_detail.dart';
import 'package:tempo/src/widgets/buttons.dart';
import 'package:tempo/src/widgets/track_row.dart';

import '../support/screen_harness.dart';

/// The Album and Artist pages on a phone turned on its side: the cover, the
/// name and Play in a pane on the left, the songs beside it, so songs show
/// at once. The height is what the shell leaves under its slim bottom row.
/// Portrait keeps the header stacked above the songs.
void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  final respond = routes({
    '/albums/tracks': manyTracks(12, album: 'Album 1', artist: 'Artist 1'),
    '/artists/tracks': [
      for (final (i, t) in manyTracks(12, artist: 'Artist 1').indexed)
        {...t, 'album': 'Album ${i % 3 + 1}'},
    ],
    '/albums': <Object>[],
    '/artists': <Object>[],
  });

  Future<void> show(
    WidgetTester tester,
    Widget page, {
    required double width,
    required double height,
    double textScale = 1,
  }) async {
    setPhone(tester, width: width, height: height, textScale: textScale);
    await tester.pumpWidget(host(page));
    await settleScreen(tester);
  }

  const album = AlbumDetailView(album: 'Album 1', artist: 'Artist 1', year: 0);
  const artist = ArtistDetailView(artist: 'Artist 1', trackCount: 12);

  /// [finder] is drawn whole inside the screen and a tap reaches it.
  void showing(WidgetTester tester, Finder finder, Size screen) {
    expect(finder.hitTestable(), findsWidgets);
    final r = tester.getRect(finder.first);
    expect(r.bottom, lessThanOrEqualTo(screen.height), reason: '$finder');
    expect(r.right, lessThanOrEqualTo(screen.width), reason: '$finder');
  }

  // 360 and 412 dp tall phones, less the shell's bottom row.
  for (final size in const [Size(800, 280), Size(915, 332)]) {
    clientTestWidgets('album, landscape $size: songs beside the cover', (
      tester,
    ) async {
      await show(tester, album, width: size.width, height: size.height);
      expect(tester.takeException(), isNull);
      final cover = tester.getRect(find.byKey(const Key('album-cover')));
      final firstSong = find.byType(TrackRow).first;
      showing(tester, find.byKey(const Key('album-cover')), size);
      showing(tester, find.widgetWithText(PillButton, 'Play'), size);
      showing(tester, find.widgetWithText(PillButton, 'Shuffle'), size);
      showing(tester, firstSong, size);
      expect(tester.getRect(firstSong).left, greaterThan(cover.right));
      // Several songs show without scrolling.
      expect(
        find.byType(TrackRow).hitTestable().evaluate().length,
        greaterThanOrEqualTo(3),
      );
    }, respond: respond);

    clientTestWidgets('artist, landscape $size: songs beside the header', (
      tester,
    ) async {
      await show(tester, artist, width: size.width, height: size.height);
      expect(tester.takeException(), isNull);
      final fan = tester.getRect(find.byKey(const Key('artist-fan')));
      final firstSong = find.byType(TrackRow).first;
      showing(tester, find.byType(PlayFab), size);
      showing(tester, find.byTooltip('Back'), size);
      showing(tester, firstSong, size);
      expect(tester.getRect(firstSong).left, greaterThanOrEqualTo(fan.right));
      expect(fan.bottom, lessThanOrEqualTo(size.height));
      expect(
        find.byType(TrackRow).hitTestable().evaluate().length,
        greaterThanOrEqualTo(3),
      );
    }, respond: respond);
  }

  for (final (name, page) in [('album', album), ('artist', artist)]) {
    clientTestWidgets('$name, landscape at the largest font: no overflow', (
      tester,
    ) async {
      await show(tester, page, width: 800, height: 280, textScale: 2);
      expect(tester.takeException(), isNull);
    }, respond: respond);
  }

  clientTestWidgets('album, portrait: the header stacks above the songs', (
    tester,
  ) async {
    await show(tester, album, width: 360, height: 800);
    expect(find.byKey(const Key('side-pane')), findsNothing);
    expect(
      tester.getRect(find.byKey(const Key('album-cover'))),
      const Rect.fromLTWH(105, 48, 150, 150),
    );
    expect(
      tester.getTopLeft(find.byType(TrackRow).first).dy,
      greaterThan(tester.getBottomLeft(find.text('Play')).dy),
    );
  }, respond: respond);

  clientTestWidgets('artist, portrait: the fan stacks above the songs', (
    tester,
  ) async {
    await show(tester, artist, width: 360, height: 800);
    expect(find.byKey(const Key('side-pane')), findsNothing);
    expect(
      tester.getRect(find.byKey(const Key('artist-fan'))),
      const Rect.fromLTWH(0, 0, 360, 250),
    );
  }, respond: respond);
}
