import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/action_executor.dart';
import 'package:tempo/src/assistant/backend.dart';
import 'package:tempo/src/assistant/command_runner.dart';
import 'package:tempo/src/assistant/handler_playback.dart';
import 'package:tempo/src/assistant/playback.dart';
import 'package:tempo/src/assistant/status.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/audio/stream_quality_providers.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/services/server_config.dart';
import 'package:tempo/src/services/service.dart';

/// Where the assistant keeps its choices. `main()` overrides this with shared
/// preferences; without an override nothing is kept between launches.
final assistantStorageProvider = Provider<AssistantStorage>(
  (ref) => MemoryAssistantStorage(),
);

/// `server|username`: whose assistant this is. Everything below is rebuilt
/// when it changes, so another account never sees a chat that is not theirs.
final assistantScopeProvider = Provider<String>((ref) {
  final server = ref.watch(serverUrlProvider);
  final auth = ref.watch(authProvider);
  final user = auth is SignedIn ? auth.session.username : '';
  return '$server|$user';
});

/// The clock. Tests move it.
final assistantNowProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

final assistantBackendProvider = Provider<AssistantBackend>(
  (ref) => AssistantApi(ref.watch(apiClientProvider)),
);

/// How long the app waits on the server, in the two places where a slow answer
/// would make a person wait for nothing.
class AssistantTimings {
  const AssistantTimings({
    this.command = const Duration(seconds: 4),
    this.firstReply = const Duration(seconds: 10),
    this.contactsRead = const Duration(seconds: 5),
  });

  /// How long the server's command reader may take. It reads the library and
  /// answers in a few milliseconds, so a longer wait means it is not going to,
  /// and the sentence goes to the assistant.
  final Duration command;

  /// How long the assistant may take to start its reply, counted from sending.
  /// After that the turn is dropped with a message, instead of leaving the
  /// person on a spinner (or, in voice mode, in silence).
  final Duration firstReply;

  /// How long reading the phone's contacts may take before a call gives up
  /// with a sentence, instead of leaving the person waiting.
  final Duration contactsRead;
}

final assistantTimingsProvider = Provider<AssistantTimings>(
  (ref) => const AssistantTimings(),
);

/// The player as the assistant may move it.
final playbackPortProvider = Provider<PlaybackPort>(
  (ref) => HandlerPlayback(ref.watch(audioHandlerProvider)),
);

/// Runs the assistant's actions. One per account, so an action id is only
/// ever run once however many turns repeat it.
final actionExecutorProvider = Provider<ActionExecutor>((ref) {
  ref.watch(assistantScopeProvider);
  return ActionExecutor(ref.watch(playbackPortProvider));
});

/// Does the commands the server reads without the model.
final voiceCommandRunnerProvider = Provider<VoiceCommandRunner>((ref) {
  ref.watch(assistantScopeProvider);
  return VoiceCommandRunner(
    player: ref.watch(playbackPortProvider),
    executor: ref.watch(actionExecutorProvider),
    playlists: () => ref.read(playlistRepositoryProvider),
    playlistsChanged: () => ref.invalidate(playlistsProvider),
  );
});

/// Whether the phone says it has no connection at all, now and as it
/// changes. A phone that cannot say is not offline.
final deviceOfflineProvider = StreamProvider<bool>((ref) async* {
  bool off(List<ConnectivityResult> results) =>
      results.isEmpty || results.every((r) => r == ConnectivityResult.none);
  final connectivity = ref.watch(connectivityProvider);
  yield off(await connectivity.checkConnectivity());
  yield* connectivity.onConnectivityChanged.map(off);
});

/// The Settings choices for the assistant.
final assistantSettingsProvider =
    NotifierProvider<AssistantSettingsNotifier, AssistantSettings>(
      AssistantSettingsNotifier.new,
    );

class AssistantSettingsNotifier extends Notifier<AssistantSettings> {
  @override
  AssistantSettings build() =>
      ref.watch(assistantStorageProvider).readSettings();

  Future<void> setSpokenReplies(bool on) =>
      _set(state.copyWith(spokenReplies: on));

  Future<void> setCaptions(bool on) => _set(state.copyWith(captions: on));

  /// Places a confirmed call directly, with no phone app. The caller has
  /// already asked for the Phone permission before turning this on.
  Future<void> setPlaceCallsDirectly(bool on) =>
      _set(state.copyWith(placeCallsDirectly: on));

  /// Listens through the phone's video call microphone (see call_mic.dart).
  Future<void> setVideoCallMic(bool on) =>
      _set(state.copyWith(videoCallMic: on));

  /// Chooses a phone voice, or the phone's default with a null [name].
  Future<void> setVoice(String? name, String? locale) => _set(
    name == null
        ? state.copyWith(clearVoice: true)
        : state.copyWith(voiceName: name, voiceLocale: locale),
  );

  Future<void> _set(AssistantSettings next) {
    if (next == state) return Future.value();
    state = next;
    return ref.read(assistantStorageProvider).writeSettings(next);
  }
}

/// Whether the Assistant tab shows, and what the server last said.
class AssistantAvailability {
  const AssistantAvailability({
    this.visible = false,
    this.status,
    this.loaded = false,
  });

  /// The tab shows.
  final bool visible;

  /// The server's latest answer, null until one has come.
  final AssistantStatus? status;

  /// The server has been asked since the app started.
  final bool loaded;
}

final assistantAvailabilityProvider =
    NotifierProvider<AssistantAvailabilityNotifier, AssistantAvailability>(
      AssistantAvailabilityNotifier.new,
    );

class AssistantAvailabilityNotifier extends Notifier<AssistantAvailability> {
  bool _disposed = false;

  @override
  AssistantAvailability build() {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    final scope = ref.watch(assistantScopeProvider);
    final cached = ref.read(assistantStorageProvider).readAvailable(scope);
    Future.microtask(refresh);
    return AssistantAvailability(visible: cached ?? false);
  }

  /// Asks the server whether the assistant is on. A server that cannot be
  /// reached leaves the tab as it was.
  Future<void> refresh() async {
    final scope = ref.read(assistantScopeProvider);
    final storage = ref.read(assistantStorageProvider);
    final lastKnown = storage.readAvailable(scope);
    final backend = ref.read(assistantBackendProvider);
    AssistantStatus? status;
    Object? error;
    try {
      status = await backend.status();
    } on Object catch (e) {
      error = e;
    }
    if (_disposed || scope != ref.read(assistantScopeProvider)) return;
    final visible = assistantTabVisible(
      status: status,
      error: error,
      lastKnown: lastKnown,
    );
    if (status != null || visible != lastKnown) {
      await storage.writeAvailable(scope, visible);
    }
    state = AssistantAvailability(
      visible: visible,
      status: status ?? state.status,
      loaded: true,
    );
  }
}
