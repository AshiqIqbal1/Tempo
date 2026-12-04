import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/widgets/full_player.dart';
import 'package:frontend/src/widgets/waveform.dart';
import 'package:http/http.dart' as http;

import '../support/screen_harness.dart';

/// The real waveform in the full player (S08): drawn from the server's peaks,
/// the played part in the accent, seekable, with the plain seek bar as the
/// fallback while peaks are not there.

const _waveformPath = '/api/v1/tracks/3/waveform';

/// What the server answers for the waveform route. Set per test.
late Future<http.Response> Function() _waveformAnswer;

Future<http.Response> _server(http.Request r) async {
  if (r.url.path == '/playlists') return jsonResponse([]);
  if (r.url.path == _waveformPath) return _waveformAnswer();
  return http.Response('not found', 404);
}

Future<http.Response> _ready([List<int>? peaks]) async => jsonResponse({
  'status': 'ready',
  'peaks': peaks ?? List.generate(120, (i) => (i * 2) % 256),
});

void _test(String name, Future<void> Function(WidgetTester tester) body) =>
    clientTestWidgets(name, body, respond: _server);

TrackModel _t(int id) => track(id, accent: '#3FD6D3');

/// Playing the last of three songs, so there is no Up next card and the
/// layout is the same as the existing full player tests.
FakeHandler _handler() {
  final queue = [for (var i = 1; i <= 3; i++) _t(i)];
  return FakeHandler()..nowPlaying(queue[2], queue: queue);
}

Future<void> _open(WidgetTester tester, {FakeHandler? handler}) async {
  setPhone(tester, width: 360, height: 800);
  final h = handler ?? _handler();
  await tester.pumpWidget(
    host(
      const Align(alignment: Alignment.bottomCenter, child: FullPlayer()),
      handler: h,
    ),
  );
  await settleScreen(tester);
  h.markPlaying(true);
  await tester.pump(Duration.zero);
  await tester.pump(Duration.zero);
}

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
    _waveformAnswer = _ready;
  });

  group('a track with peaks', () {
    _test('shows the waveform in place of the plain track', (tester) async {
      await _open(tester);
      expect(find.byKey(const Key('waveform')), findsOneWidget);
      expect(find.byKey(const Key('seek-track')), findsNothing);
      // The seek bar stays for the semantics, so a screen reader still
      // hears the position and can adjust it.
      expect(find.byKey(const Key('seek-bar')), findsOneWidget);
    });

    _test('draws the 120 peaks the server sent', (tester) async {
      final peaks = List.generate(120, (i) => i);
      _waveformAnswer = () => _ready(peaks);
      await _open(tester);
      final view = tester.widget<WaveformView>(find.byType(WaveformView));
      expect(view.peaks, peaks);
    });

    _test('a silent track is a flat waveform, not the plain bar', (
      tester,
    ) async {
      _waveformAnswer = () => _ready(List.filled(120, 0));
      await _open(tester);
      final view = tester.widget<WaveformView>(find.byType(WaveformView));
      expect(view.peaks, everyElement(0));
      expect(find.byKey(const Key('seek-track')), findsNothing);
    });

    _test('the played part is the track accent and follows the position', (
      tester,
    ) async {
      final h = _handler();
      await _open(tester, handler: h);
      (h.player as FakePlayer).positions.add(const Duration(minutes: 1));
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);

      final view = tester.widget<WaveformView>(find.byType(WaveformView));
      expect(view.progress, closeTo(1 / 3, 0.01));
      expect(view.played.toARGB32(), 0xFF3FD6D3);
    });

    _test('tapping the waveform seeks to that point', (tester) async {
      final h = _handler();
      await _open(tester, handler: h);
      final rect = tester.getRect(find.byKey(const Key('waveform')));
      await tester.tapAt(Offset(rect.left + rect.width * 0.25, rect.center.dy));
      expect(h.seeked.single.inSeconds, closeTo(45, 1));
    });

    _test('dragging along the waveform seeks as it goes', (tester) async {
      final h = _handler();
      await _open(tester, handler: h);
      final rect = tester.getRect(find.byKey(const Key('waveform')));
      final gesture = await tester.startGesture(
        Offset(rect.left + 4, rect.center.dy),
      );
      await gesture.moveTo(
        Offset(rect.left + rect.width * 0.5, rect.center.dy),
      );
      await gesture.moveTo(
        Offset(rect.left + rect.width * 0.75, rect.center.dy),
      );
      await gesture.up();
      expect(h.seeked, isNotEmpty);
      expect(h.seeked.last.inSeconds, closeTo(135, 3));
    });
  });

  group('the plain seek bar until peaks arrive', () {
    _test(
      'a track still being analysed shows the seek bar, then the waveform',
      (tester) async {
        var answers = 0;
        _waveformAnswer = () async {
          answers++;
          if (answers == 1) {
            return http.Response(
              jsonEncode({'status': 'pending', 'peaks': null}),
              202,
              headers: {'content-type': 'application/json'},
            );
          }
          return _ready();
        };
        await _open(tester);
        expect(find.byKey(const Key('seek-track')), findsOneWidget);
        expect(find.byKey(const Key('waveform')), findsNothing);

        // The app asks again after its poll interval.
        await tester.pump(const Duration(seconds: 2));
        await settleScreen(tester);
        expect(find.byKey(const Key('waveform')), findsOneWidget);
        expect(find.byKey(const Key('seek-track')), findsNothing);
      },
    );

    _test('a failed analysis keeps the seek bar, and seeking works', (
      tester,
    ) async {
      _waveformAnswer = () async =>
          jsonResponse({'status': 'failed', 'peaks': null});
      final h = _handler();
      await _open(tester, handler: h);
      expect(find.byKey(const Key('seek-track')), findsOneWidget);
      expect(find.byKey(const Key('waveform')), findsNothing);

      final rect = tester.getRect(find.byKey(const Key('seek-bar')));
      await tester.tapAt(Offset(rect.left + rect.width * 0.5, rect.center.dy));
      expect(h.seeked.single.inSeconds, closeTo(90, 1));
    });

    _test('a missing file keeps the seek bar', (tester) async {
      _waveformAnswer = () async => http.Response('not found', 404);
      await _open(tester);
      expect(find.byKey(const Key('seek-track')), findsOneWidget);
      expect(find.byKey(const Key('waveform')), findsNothing);
    });
  });
}
