import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/main.dart';
import 'package:tempo/src/api/media_urls.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/audio/stream_quality.dart';
import 'package:tempo/src/audio/stream_quality_providers.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/services/server_config.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/appearance.dart';
import 'package:tempo/src/theme/appearance_providers.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';

// ---------------------------------------------------------------------------
// Fixtures

/// The server every hosted screen talks to.
const testServer = 'http://tempo.test:8081';

/// Stream and artwork URLs on [testServer].
final testMedia = MediaUrls(Uri.parse(testServer));

Map<String, dynamic> trackJson(
  int id, {
  String? title,
  String artist = 'Artist',
  String album = 'Album',
  Object? accent = _absent,
  double duration = 180,
}) => {
  'id': id,
  'title': title ?? 'Track $id',
  'artist': artist,
  'album': album,
  'path': '/music/$id.mp3',
  'duration': duration,
  if (!identical(accent, _absent)) 'accent': accent,
};

const Object _absent = Object();

TrackModel track(
  int id, {
  String? title,
  String artist = 'Artist',
  String album = 'Album',
  Object? accent = _absent,
  double duration = 180,
}) => TrackModel.tryParse(
  trackJson(
    id,
    title: title,
    artist: artist,
    album: album,
    accent: accent,
    duration: duration,
  ),
)!;

http.Response jsonResponse(Object? body, [int status = 200]) =>
    http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

/// A 360 x 800 dp phone at 2x, optionally with a larger font scale. Resets
/// itself when the test ends.
void setPhone(
  WidgetTester tester, {
  double width = 360,
  double height = 800,
  double textScale = 1.0,
  double dpr = 2.0,
}) {
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = Size(width * dpr, height * dpr);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
  });
}

/// Loads the bundled fonts so text measures and paints as it does on a phone.
/// Without this `flutter test` draws every glyph as a 1 em box.
Future<void> loadBundledFonts() async {
  Future<void> load(String family, String path) async {
    final bytes = File(path).readAsBytesSync();
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.sublistView(bytes)));
    await loader.load();
  }

  await load('Inter', 'assets/fonts/Inter/Inter-Variable.ttf');
  await load(
    'Space Grotesk',
    'assets/fonts/SpaceGrotesk/SpaceGrotesk-Variable.ttf',
  );
}

// ---------------------------------------------------------------------------
// Audio

/// Records what the UI asks for; never touches platform playback.
class FakeHandler extends TempoAudioHandler {
  final List<List<TrackModel>> loaded = [];
  final List<int> loadedIndex = [];
  final FakePlayer fakePlayer = FakePlayer();
  List<TrackModel> fakeTracks = [];
  int fakeIndex = 0;
  int shuffles = 0;
  int plays = 0;
  int pauses = 0;
  int skipsNext = 0;
  int skipsPrevious = 0;
  int loopCycles = 0;
  int removed = -1;

  /// How many times the queue was cleared.
  int clears = 0;

  /// When set, a removal reaches the player's index and order only once this
  /// completes, as the native player reports removals asynchronously. The
  /// track list changes at once, as the real handler's does.
  Completer<void>? removeGate;

  /// The player's play order as last reported, in queue positions.
  List<int>? _seenOrder;

  List<int> get _order =>
      _seenOrder ?? [for (var i = 0; i < fakeTracks.length; i++) i];
  final List<Duration> seeked = [];

  /// When set, this is what the queue says plays next, whatever the order
  /// of [fakeTracks]. It stands in for a shuffled queue, whose upcoming
  /// order differs from the list order.
  List<TrackModel>? upcomingOverride;

  /// When set, the song a wrap-around (repeat all) starts from. Stands in
  /// for a shuffled queue, whose first song is not the first in the list.
  TrackModel? wrapOverride;

  /// Shows [t] as the current item, as the real handler does.
  void nowPlaying(TrackModel t, {List<TrackModel>? queue}) {
    fakeTracks = queue ?? [t];
    _seenOrder = null;
    fakeIndex = fakeTracks.indexWhere((x) => x.id == t.id).clamp(0, 1 << 20);
    mediaItem.add(
      MediaItem(
        id: t.id.toString(),
        title: t.title,
        artist: t.artist,
        album: t.album,
        duration: t.durationValue,
        artUri: testMedia.art(t.id),
        extras: {'accent': t.accent},
      ),
    );
    playbackState.add(PlaybackState(playing: true));
  }

  /// Sets the playing flag. The real handler's constructor listens to its
  /// own player, whose first events broadcast `playing: false` shortly after
  /// construction, so call this after the screen has settled.
  void markPlaying(bool playing) =>
      playbackState.add(PlaybackState(playing: playing));

  @override
  AudioPlayer get player => fakePlayer;

  /// The equalizer the Equalizer sheet drives. Never touches the platform.
  final FakeEqualizer fakeEqualizer = FakeEqualizer();

  @override
  AndroidEqualizer get equalizer => fakeEqualizer;

  @override
  List<TrackModel> get tracks => fakeTracks;

  @override
  TrackModel? get currentTrack =>
      fakeIndex < fakeTracks.length ? fakeTracks[fakeIndex] : null;

  @override
  List<QueueEntry> get upcomingEntries {
    if (upcomingOverride == null) {
      final order = _order;
      final pos = order.indexOf(fakeIndex);
      if (pos < 0) return const [];
      return [
        for (final i in order.skip(pos + 1))
          if (i < fakeTracks.length) QueueEntry(i, fakeTracks[i]),
      ];
    }
    final tracks =
        upcomingOverride ??
        (fakeIndex + 1 < fakeTracks.length
            ? fakeTracks.sublist(fakeIndex + 1)
            : <TrackModel>[]);
    return [
      for (final t in tracks)
        QueueEntry(
          fakeTracks.indexWhere((f) => f.id == t.id).clamp(0, 1 << 30),
          t,
        ),
    ];
  }

  @override
  QueueEntry? get firstEntry {
    final first = wrapOverride ?? (fakeTracks.isEmpty ? null : fakeTracks[0]);
    if (first == null) return null;
    return QueueEntry(fakeTracks.indexWhere((f) => f.id == first.id), first);
  }

  @override
  int? get currentIndex => fakeIndex;

  @override
  bool get hasQueue => fakeTracks.isNotEmpty;

  @override
  Future<void> loadQueue(List<TrackModel> tracks, int initialIndex) async {
    loaded.add(List.of(tracks));
    loadedIndex.add(initialIndex);
    nowPlaying(tracks[initialIndex], queue: tracks);
  }

  @override
  Future<void> play() async => plays++;

  @override
  Future<void> pause() async => pauses++;

  @override
  Future<void> skipToNext() async => skipsNext++;

  @override
  Future<void> skipToPrevious() async => skipsPrevious++;

  @override
  Future<void> seek(Duration position) async => seeked.add(position);

  @override
  void cycleLoopMode() => loopCycles++;

  @override
  Future<void> clearQueue() async {
    clears++;
    fakeTracks = [];
    fakeIndex = 0;
    _seenOrder = null;
    mediaItem.add(null);
    queue.add(const []);
  }

  @override
  void toggleShuffle() => shuffles++;

  @override
  Future<void> removeFromQueue(int index) async {
    removed = index;
    if (index < 0 || index >= fakeTracks.length) return;
    _seenOrder ??= [for (var i = 0; i < fakeTracks.length; i++) i];
    fakeTracks.removeAt(index);
    final gate = removeGate;
    if (gate != null) await gate.future;
    _seenOrder = [
      for (final i in _seenOrder!)
        if (i != index) i > index ? i - 1 : i,
    ];
    if (index < fakeIndex) fakeIndex--;
    // The real handler's queue stream emits once the player drops the song.
    queue.add([
      for (final t in fakeTracks)
        MediaItem(id: t.id.toString(), title: t.title, artist: t.artist),
    ]);
  }

  /// Moves playback to queue position [index], as the player does when a
  /// track ends on its own.
  void advanceTo(int index) {
    fakeIndex = index;
    mediaItem.add(
      MediaItem(
        id: fakeTracks[index].id.toString(),
        title: fakeTracks[index].title,
        artist: fakeTracks[index].artist,
      ),
    );
  }

  @override
  void skipToIndex(int index) => fakeIndex = index;
}

/// One equalizer band that remembers the gain it was given.
class FakeEqBand extends Fake implements AndroidEqualizerBand {
  FakeEqBand(this.index, this.centerFrequency);

  @override
  final int index;

  @override
  final double centerFrequency;

  double gainValue = 0;

  @override
  Future<void> setGain(double gain) async => gainValue = gain;
}

class FakeEqParams extends Fake implements AndroidEqualizerParameters {
  FakeEqParams()
    : bands = [
        for (final (i, hz) in [60.0, 230.0, 910.0, 3600.0, 14000.0].indexed)
          FakeEqBand(i, hz),
      ];

  @override
  final List<AndroidEqualizerBand> bands;

  @override
  double get minDecibels => -15;

  @override
  double get maxDecibels => 15;

  List<double> get gains => [
    for (final b in bands) (b as FakeEqBand).gainValue,
  ];
}

/// Stands in for the Android equalizer. [parameters] answers at once unless
/// a test swaps in a future that never completes (no audio session yet).
class FakeEqualizer extends Fake implements AndroidEqualizer {
  final FakeEqParams params = FakeEqParams();
  late Future<AndroidEqualizerParameters> parametersFuture = Future.value(
    params,
  );
  bool enabledValue = false;
  final List<bool> enabledCalls = [];

  @override
  Future<AndroidEqualizerParameters> get parameters => parametersFuture;

  @override
  Future<void> setEnabled(bool enabled) async {
    enabledValue = enabled;
    enabledCalls.add(enabled);
  }
}

/// Just the parts of [AudioPlayer] the screens listen to.
class FakePlayer extends Fake implements AudioPlayer {
  final positions = StreamController<Duration>.broadcast();
  Duration? fakeDuration = const Duration(minutes: 3);
  final List<Duration> seeks = [];
  double fakeVolume = 1;

  @override
  Stream<Duration> get positionStream => positions.stream;

  @override
  Duration? get duration => fakeDuration;

  bool fakeShuffle = false;
  LoopMode fakeLoop = LoopMode.off;
  final _shuffleChanges = StreamController<bool>.broadcast();
  final _loopChanges = StreamController<LoopMode>.broadcast();

  void setShuffle(bool on) {
    fakeShuffle = on;
    _shuffleChanges.add(on);
  }

  void setLoop(LoopMode mode) {
    fakeLoop = mode;
    _loopChanges.add(mode);
  }

  @override
  bool get shuffleModeEnabled => fakeShuffle;

  @override
  Stream<bool> get shuffleModeEnabledStream async* {
    yield fakeShuffle;
    yield* _shuffleChanges.stream;
  }

  @override
  Stream<LoopMode> get loopModeStream async* {
    yield fakeLoop;
    yield* _loopChanges.stream;
  }

  @override
  Stream<double> get volumeStream => Stream.value(fakeVolume);

  @override
  Future<void> setVolume(double v) async => fakeVolume = v;

  @override
  Future<void> seek(Duration? position, {int? index}) async =>
      seeks.add(position ?? Duration.zero);
}

// ---------------------------------------------------------------------------
// Covers

/// Synthetic album art so screenshots have something to show, and so tests
/// never reach the network. Built once per test run.
class TestCovers {
  static final Map<int, Uint8List> _png = {};

  static const _palette = <List<int>>[
    [0xFFFF5E62, 0xFFFF9966, 0xFF28143C],
    [0xFF26D0CE, 0xFF1A2980, 0xFF0A0A1E],
    [0xFFF7971E, 0xFFFFD200, 0xFF3C140A],
    [0xFF8E2DE2, 0xFF4A00E0, 0xFFFF78C8],
    [0xFF11998E, 0xFF38EF7D, 0xFF052828],
    [0xFFFC466B, 0xFF3F5EFB, 0xFF140A28],
    [0xFFFFD89B, 0xFF19547B, 0xFFF07850],
    [0xFFEE0979, 0xFFFF6A00, 0xFF1E001E],
  ];

  static Future<void> prepare() async {
    if (_png.isNotEmpty) return;
    for (var i = 0; i < _palette.length; i++) {
      final p = _palette[i];
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec);
      const size = 256.0;
      final rect = Rect.fromLTWH(0, 0, size, size);
      canvas.drawRect(
        rect,
        Paint()
          ..shader = ui.Gradient.linear(Offset.zero, const Offset(size, size), [
            Color(p[0]),
            Color(p[1]),
          ]),
      );
      canvas.drawCircle(
        Offset(size * (0.25 + 0.1 * (i % 4)), size * 0.3),
        size * 0.42,
        Paint()
          ..shader = ui.Gradient.radial(
            Offset(size * 0.3, size * 0.3),
            size * 0.42,
            [Color(p[2]), Color(p[2]).withValues(alpha: 0)],
          ),
      );
      final img = await rec.endRecording().toImage(256, 256);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      _png[i] = data!.buffer.asUint8List();
    }
  }

  /// Resolver for [CoverImages]: the same url always gets the same cover,
  /// and a url containing `missing` gets none (an image that fails).
  static ImageProvider resolve(String url) {
    if (url.contains('missing')) return _FailingImage(url);
    final key = url.hashCode.abs() % _palette.length;
    return MemoryImage(_png[key]!);
  }

  /// Lets decoded images land. Image decoding is real async work, so a
  /// plain `pump` is not enough.
  static Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }
}

class _FailingImage extends ImageProvider<_FailingImage> {
  const _FailingImage(this.url);
  final String url;

  @override
  Future<_FailingImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _FailingImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(
    Future<ImageInfo>.error(StateError('no cover for $url')),
  );

  @override
  bool operator ==(Object other) => other is _FailingImage && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

// ---------------------------------------------------------------------------
// Hosting

/// A wallpaper colour that is whatever the test says; never touches the
/// platform.
class FakeWallpaper implements WallpaperAccentSource {
  const FakeWallpaper(this.colour);
  final Color? colour;

  @override
  Future<Color?> read() async => colour;
}

/// Production [TempoApp] (theme, accent scope) around [home], with a fake
/// audio handler, synthetic covers, in-memory Appearance and no wallpaper
/// colour unless [wallpaper] gives one.
///
/// [network] is what the phone's connection reports over time (Wi-Fi unless
/// a test says otherwise). [streaming] holds the C5 quality choices.
Widget host(
  Widget home, {
  FakeHandler? handler,
  AppearanceStorage? appearance,
  StreamingStorage? streaming,
  Stream<NetworkKind>? network,
  WallpaperAccentSource wallpaper = const FakeWallpaper(null),
  List<Override> overrides = const [],
}) {
  return ProviderScope(
    overrides: [
      audioHandlerProvider.overrideWithValue(handler ?? FakeHandler()),
      appearanceStorageProvider.overrideWithValue(
        appearance ?? MemoryAppearanceStorage(),
      ),
      streamingStorageProvider.overrideWithValue(
        streaming ?? MemoryStreamingStorage(),
      ),
      networkKindProvider.overrideWith(
        (ref) => network ?? Stream.value(NetworkKind.wifi),
      ),
      wallpaperAccentSourceProvider.overrideWithValue(wallpaper),
      serverUrlProvider.overrideWith(_TestServerUrl.new),
      httpClientProvider.overrideWithValue(_ZoneClient()),
      ...overrides,
    ],
    child: CoverImages(
      resolver: TestCovers.resolve,
      child: TempoApp(home: home),
    ),
  );
}

class _TestServerUrl extends ServerUrlNotifier {
  @override
  Uri? build() => Uri.parse(testServer);
}

/// Sends each request through the `package:http` client of the zone it is
/// made in, so a test's [http.runWithClient] answers the app's calls.
class _ZoneClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      http.Client().send(request);
}

/// Runs [body] with every `package:http` call routed to [respond].
void clientTestWidgets(
  String name,
  Future<void> Function(WidgetTester tester) body, {
  required Future<http.Response> Function(http.Request request) respond,
}) {
  testWidgets(name, (tester) {
    return http.runWithClient(() => body(tester), () => MockClient(respond));
  });
}

/// A router over fixed responses: `{'/albums': [...], ...}` by path. Any
/// other path is a 404, so a screen that calls something unexpected fails
/// loudly in the test rather than hanging.
Future<http.Response> Function(http.Request) routes(
  Map<String, Object?> byPath,
) {
  return (req) async {
    final hit = byPath[req.url.path];
    if (hit == null) return http.Response('not found', 404);
    if (hit is http.Response) return hit;
    return jsonResponse(hit);
  };
}

List<Map<String, dynamic>> manyTracks(
  int n, {
  String? title,
  String artist = 'Artist',
  String album = 'Album',
}) => [
  for (var i = 1; i <= n; i++)
    trackJson(
      i,
      title: title ?? 'Track $i',
      artist: artist,
      album: album,
      accent: i.isEven ? '#3FD6D3' : '#FF7A64',
    ),
];

/// Strings that stress layout: very long, right-to-left, CJK, emoji.
class Edge {
  static final longTitle =
      'An Exceptionally Long Track Title That Keeps Going ${'and going ' * 12}'
      'until it must be cut off';
  static final longArtist =
      'The Extraordinarily Verbose Orchestra Featuring Many Guest Artists '
      '${'and more ' * 10}';
  static const arabic = 'أغنية طويلة جدا باللغة العربية مع كلمات كثيرة';
  static const hebrew = 'שיר ארוך מאוד בעברית עם הרבה מילים';
  static const japanese = '夜明けの歌 とても長いタイトルの日本語の曲名がここに入ります';
  static const emoji = '🎵🔥 Party Mix 🎉🎶 ✨ with emoji 🥳';
  static const mixed = 'Beyoncé & Sigur Rós – Ælfred Ünïcode (Deluxe)';
}

/// Lets real async work finish: isolates started by `compute`, image
/// decoding, `MockClient` replies. A plain `pump` runs fake time only, so a
/// screen that fetches in `initState` needs this before it shows data.
Future<void> settleScreen(WidgetTester tester, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

int clampInt(int v, int lo, int hi) => math.min(hi, math.max(lo, v));
