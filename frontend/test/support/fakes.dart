import 'dart:async';
import 'dart:convert';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/main.dart';
import 'package:tempo/src/audio/eq_store.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/audio/stream_quality.dart';
import 'package:tempo/src/audio/stream_quality_providers.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/auth/session.dart';
import 'package:tempo/src/auth/session_store.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/links/connect_link.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/services/server_config.dart';
import 'package:tempo/src/services/service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Just enough of [AudioPlayer] for the mini player's progress bar.
class FakeAudioPlayer implements AudioPlayer {
  @override
  Stream<Duration> get positionStream => Stream.value(Duration.zero);

  @override
  Duration? get duration => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Audio handler stand-in so widget tests never touch platform channels.
class FakeAudioHandler extends BaseAudioHandler implements TempoAudioHandler {
  @override
  final AudioPlayer player = FakeAudioPlayer();

  final List<Uri?> serverChanges = [];

  /// Every session token the app handed the handler: the token on sign in,
  /// null on sign out or expiry.
  final List<String?> sessions = [];

  @override
  Stream<String> get playbackErrors => const Stream.empty();

  @override
  Future<void> setSession(String? token) async {
    sessions.add(token);
  }

  @override
  void setStreamQuality(StreamQuality quality) {}

  final List<List<TrackModel>> loadedQueues = [];
  final List<TrackModel> _queue = [];

  @override
  Future<void> setServer(Uri? baseUrl) async {
    serverChanges.add(baseUrl);
  }

  @override
  Future<void> loadQueue(List<TrackModel> tracks, int initialIndex) async {
    loadedQueues.add(List.of(tracks));
    _queue
      ..clear()
      ..addAll(tracks);
    final track = tracks[initialIndex];
    mediaItem.add(
      MediaItem(
        id: track.id.toString(),
        title: track.title,
        artist: track.artist,
      ),
    );
  }

  @override
  Future<void> appendToQueue(List<TrackModel> newTracks) async {
    _queue.addAll(newTracks);
  }

  @override
  void toggleShuffle() {}

  @override
  bool get hasQueue => _queue.isNotEmpty;

  @override
  List<TrackModel> get tracks => List.unmodifiable(_queue);

  @override
  TrackModel? get currentTrack => _queue.isEmpty ? null : _queue.first;

  @override
  List<QueueEntry> get upcomingEntries => [
    for (var i = 1; i < _queue.length; i++) QueueEntry(i, _queue[i]),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A canned response for [FakeServer].
class FakeResponse {
  const FakeResponse(
    this.body, {
    this.status = 200,
    this.delay = Duration.zero,
    this.headers = const {},
  });

  /// Encoded as JSON unless it is already a [String].
  final Object? body;
  final int status;
  final Duration delay;
  final Map<String, String> headers;
}

/// An in-memory Tempo server backed by [MockClient].
///
/// Routes are keyed by `METHOD /path`. Unknown routes return 404.
class FakeServer {
  FakeServer() {
    client = MockClient(_handle);
  }

  late final MockClient client;

  /// When true, every request fails as if the connection was refused.
  bool down = false;

  /// When true, every request hangs forever.
  bool hang = false;

  final Map<String, FakeResponse Function(http.Request request)> _routes = {};
  final List<http.Request> requests = [];

  void on(String method, String path, FakeResponse Function(http.Request) fn) {
    _routes['$method $path'] = fn;
  }

  void json(
    String method,
    String path,
    Object? body, {
    int status = 200,
    Duration delay = Duration.zero,
    Map<String, String> headers = const {},
  }) {
    on(
      method,
      path,
      (_) => FakeResponse(body, status: status, delay: delay, headers: headers),
    );
  }

  /// Answers `GET /health` and every list endpoint, with an empty library.
  void healthyEmpty() {
    json('GET', '/health', {'status': 'ok'});
    json('GET', '/tracks/shuffle', null);
    json('GET', '/tracks/search', null);
    json('GET', '/artists', <Object>[]);
    json('GET', '/albums', <Object>[]);
    json('GET', '/playlists', null);
  }

  /// Answers every list endpoint with a small library.
  void healthyWithMusic() {
    json('GET', '/health', {'status': 'ok'});
    json('GET', '/tracks/shuffle', [
      track(1, 'First Song'),
      track(2, 'Second Song'),
    ]);
    json('GET', '/tracks/search', [track(1, 'First Song')]);
    json('GET', '/artists', [
      {'artist': 'Artist One', 'track_count': 7},
    ]);
    json('GET', '/albums', [
      {
        'album': 'Album One',
        'artist': 'Artist One',
        'track_count': 7,
        'year': 2020,
        'first_track_id': 1,
      },
    ]);
    json('GET', '/artists/tracks', [track(1, 'First Song')]);
    json('GET', '/playlists', [
      {'id': 1, 'name': 'Road Trip', 'track_count': 2},
    ]);
    json('GET', '/playlists/1/tracks', [
      track(1, 'First Song'),
      track(2, 'Second Song'),
    ]);
    json('POST', '/playlists/1/tracks', null, status: 204);
    json('POST', '/playlists', {'id': 2}, status: 201);
    json('DELETE', '/playlists/1', null, status: 204);
    json('POST', '/scan', {'status': 'scan started'});
  }

  Future<http.Response> _handle(http.Request request) async {
    requests.add(request);
    if (down) {
      throw http.ClientException('Connection refused', request.url);
    }
    if (hang) {
      return Completer<http.Response>().future;
    }
    final fn = _routes['${request.method} ${request.url.path}'];
    if (fn == null) {
      return http.Response('404 page not found', 404);
    }
    final response = fn(request);
    if (response.delay > Duration.zero) {
      await Future<void>.delayed(response.delay);
    }
    final body = response.body;
    final text = body is String ? body : jsonEncode(body);
    return http.Response(
      text,
      response.status,
      headers: {'content-type': 'application/json', ...response.headers},
    );
  }

  /// Requests whose path is [path].
  List<http.Request> requestsTo(String path) =>
      requests.where((r) => r.url.path == path).toList();
}

Map<String, Object?> track(
  int id,
  String title, {
  String artist = 'Artist One',
  String album = 'Album One',
}) => {
  'id': id,
  'title': title,
  'artist': artist,
  'album': album,
  'duration': 180.0,
};

/// The person every [pumpTempo] test is signed in as unless it says otherwise.
const testSession = Session(
  token: 'test-token',
  username: 'alice',
  role: 'admin',
);

/// Pumps [home] (the server gate by default) with the fake server, fake
/// audio handler and in-memory preferences.
///
/// The app starts signed in as [testSession]. Pass `session: null` for a
/// signed-out start, and the same [sessionStore] to a second pump to play
/// kill and reopen. [links] are the deep links the phone delivers. With
/// [app] the screens sit under the real [TempoApp] (theme, link handling and
/// cover headers) instead of a bare [MaterialApp].
Future<SharedPreferences> pumpTempo(
  WidgetTester tester, {
  required FakeServer server,
  FakeAudioHandler? handler,
  String? savedServerUrl,
  Widget? home,
  Session? session = testSession,
  SessionStore? sessionStore,
  DeepLinkSource? links,
  bool app = false,
  List<Override> overrides = const [],
}) async {
  SharedPreferences.setMockInitialValues(
    savedServerUrl == null ? {} : {serverUrlPrefsKey: savedServerUrl},
  );
  final prefs = await SharedPreferences.getInstance();
  // Tall enough that the Library's song list, below the hero, mixes and
  // browse tiles, is on screen.
  tester.view.physicalSize = const Size(800, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        httpClientProvider.overrideWithValue(server.client),
        audioHandlerProvider.overrideWithValue(handler ?? FakeAudioHandler()),
        initialSessionProvider.overrideWithValue(session),
        sessionStoreProvider.overrideWithValue(
          sessionStore ?? MemorySessionStore(session),
        ),
        if (links != null) deepLinkSourceProvider.overrideWithValue(links),
        ...overrides,
        if (app)
          networkKindProvider.overrideWith(
            (ref) => Stream.value(NetworkKind.wifi),
          ),
      ],
      child: app
          ? TempoApp(home: home)
          : MaterialApp(home: home ?? const ServerGate()),
    ),
  );
  return prefs;
}

/// What the phone delivers when a `tempo://` link is opened: [initial] when
/// the app is started by it, and whatever [open] sends while it runs.
class FakeDeepLinks implements DeepLinkSource {
  FakeDeepLinks([this.initial]);

  final Uri? initial;
  final _later = StreamController<Uri>.broadcast();

  void open(Uri link) => _later.add(link);

  @override
  Stream<Uri> get links async* {
    final first = initial;
    if (first != null) yield first;
    yield* _later.stream;
  }
}

/// A [TrackModel] for tests that need a model rather than server JSON.
TrackModel trackModel(
  int id, {
  String? title,
  String artist = 'Artist One',
  String album = 'Album One',
}) => TrackModel.tryParse(
  track(id, title ?? 'Track $id', artist: artist, album: album),
)!;

/// Server JSON for track [id], with fields the real server also sends.
Map<String, dynamic> trackJson(
  int id, {
  String? title,
  String artist = 'Artist',
  String album = 'Album',
}) => {
  'id': id,
  'title': title ?? 'Track $id',
  'artist': artist,
  'album': album,
  'path': '/m/$id.mp3',
  'year': 2020,
  'duration': 180.0,
};

http.Response jsonResponse(Object body, [int status = 200]) =>
    http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

/// Audio handler double built on the real handler: records what the UI asks
/// for and never touches platform playback.
class FakeHandler extends TempoAudioHandler {
  FakeHandler() : super(eqStore: FakeEqStore());

  final List<List<TrackModel>> loaded = [];
  final List<int> loadedIndex = [];
  int stops = 0;
  Completer<void>? loadGate;
  TrackModel? fakeCurrent;
  List<QueueEntry> fakeUpcoming = [];

  @override
  Future<void> loadQueue(List<TrackModel> tracks, int initialIndex) async {
    if (loadGate != null) await loadGate!.future;
    loaded.add(List.of(tracks));
    loadedIndex.add(initialIndex);
  }

  @override
  Future<void> stop() async => stops++;

  @override
  TrackModel? get currentTrack => fakeCurrent;

  @override
  List<QueueEntry> get upcomingEntries => fakeUpcoming;

  @override
  int? get currentIndex => 0;
}

const _testServer = 'http://tempo.test:8081';

class _FixedServerUrl extends ServerUrlNotifier {
  @override
  Uri? build() => Uri.parse(_testServer);
}

Future<http.Response> Function(http.Request)? _activeHandler;

/// Runs a widget test whose server calls are answered by [handler].
void clientTestWidgets(
  String name,
  Future<void> Function(WidgetTester tester) body, {
  required Future<http.Response> Function(http.Request request) handler,
}) {
  testWidgets(name, (tester) async {
    _activeHandler = handler;
    await body(tester);
  });
}

/// Hosts [child] against the server answered by [clientTestWidgets].
Widget host(Widget child, {required FakeHandler handler, FakeEqStore? eq}) {
  final active = _activeHandler;
  return ProviderScope(
    overrides: [
      serverUrlProvider.overrideWith(_FixedServerUrl.new),
      if (active != null)
        httpClientProvider.overrideWithValue(MockClient(active)),
      audioHandlerProvider.overrideWithValue(handler),
      if (eq != null) eqStoreProvider.overrideWithValue(eq),
    ],
    child: MaterialApp(home: child),
  );
}

/// In-memory [EqStore] that counts saves.
class FakeEqStore extends EqStore {
  FakeEqStore([this.stored = const EqSettings()]);
  EqSettings stored;
  int saves = 0;

  @override
  Future<EqSettings> load() async => stored;

  @override
  Future<void> save(EqSettings settings) async {
    saves++;
    stored = settings;
  }
}
