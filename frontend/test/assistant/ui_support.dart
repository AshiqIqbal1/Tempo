import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';
import 'package:tempo/src/data/playlist_repository.dart';
import 'package:tempo/src/data/providers.dart';

import '../support/screen_harness.dart';
import 'fake_playback.dart';
import 'fake_voice.dart';
import 'fake_wake.dart';
import 'support.dart';

/// Everything the assistant screens talk to, faked: the server, the player,
/// the recognizer, the voice, the microphone permission, the audio session
/// and the playlist API.
class AssistantUi {
  AssistantUi({
    MicStatus mic = MicStatus.granted,
    bool consentAccepted = true,
    AssistantSettings? settings,
    bool? available = true,
    this.fakeBackend = true,
  }) : micPort = FakeMic(mic) {
    if (consentAccepted) storage.writeConsent(scope, testConsent.version);
    if (settings != null) storage.writeSettings(settings);
    if (available != null) storage.writeAvailable(scope, available);
    client.autoFinish = true;
    // Voice mode listens as it did, hands free, unless a test turns the wake
    // word on.
    wake.supported = false;
    input.mic = wake.mic;
  }

  static const scope = 'test|ana';

  /// False to let the real client talk to the test's HTTP stub instead.
  final bool fakeBackend;

  final backend = FakeAssistantBackend();
  final storage = MemoryAssistantStorage();
  final player = FakePlayback();
  final input = FakeSpeechInput();
  final client = FakeSpeechClient();
  final audio = FakeVoiceAudio();
  final wake = FakeWakeWord();
  final cue = FakeWakeCue();
  final FakeMic micPort;

  /// What the phone says about its connection: true is no connection.
  final network = StreamController<bool>.broadcast();

  /// What the playlist API was asked.
  final List<String> playlistLog = [];

  /// The time the assistant believes it is.
  DateTime now = DateTime.utc(2030, 1, 1, 12);

  VoiceTimings timings = const VoiceTimings();

  late final PlaylistRepository playlists = PlaylistRepository(
    ApiClient(
      baseUrl: Uri.parse(testServer),
      httpClient: MockClient((request) async {
        playlistLog.add('${request.method} ${request.url.path}');
        http.Response ok(Object body) => http.Response(
          jsonEncode(body),
          200,
          headers: {'content-type': 'application/json'},
        );
        if (request.url.path == '/playlists' && request.method == 'POST') {
          return ok({'id': 9});
        }
        if (request.method == 'GET' && request.url.path.endsWith('/tracks')) {
          return ok(<Object>[]);
        }
        return ok({});
      }),
    ),
  );

  List<Override> get overrides => [
    if (fakeBackend) assistantBackendProvider.overrideWithValue(backend),
    assistantStorageProvider.overrideWithValue(storage),
    assistantScopeProvider.overrideWithValue(scope),
    assistantNowProvider.overrideWithValue(() => now),
    playbackPortProvider.overrideWithValue(player),
    deviceOfflineProvider.overrideWith((ref) async* {
      yield false;
      yield* network.stream;
    }),
    speechInputProvider.overrideWithValue(input),
    speechClientProvider.overrideWithValue(client),
    micPermissionProvider.overrideWithValue(micPort),
    voiceAudioProvider.overrideWithValue(audio),
    voiceTimingsProvider.overrideWithValue(timings),
    wakeWordProvider.overrideWithValue(wake),
    wakeCueProvider.overrideWithValue(cue),
    playlistRepositoryProvider.overrideWithValue(playlists),
  ];

  Widget app(
    Widget home, {
    FakeHandler? handler,
    List<Override> extraOverrides = const [],
  }) => host(
    home,
    handler: handler,
    overrides: [...overrides, ...extraOverrides],
  );

  void dispose() => network.close();
}

/// Lets streams, timers and short animations run.
Future<void> settleUi(WidgetTester tester, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Shows [home] on a phone and lets it settle.
Future<void> showAssistant(
  WidgetTester tester,
  AssistantUi ui,
  Widget home, {
  FakeHandler? handler,
  double textScale = 1.0,
}) async {
  setPhone(tester, textScale: textScale);
  await tester.pumpWidget(ui.app(home, handler: handler));
  await settleUi(tester);
}
