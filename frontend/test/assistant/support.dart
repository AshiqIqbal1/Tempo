import 'dart:async';

import 'package:tempo/src/assistant/backend.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/history.dart';
import 'package:tempo/src/assistant/request.dart';
import 'package:tempo/src/assistant/status.dart';
import 'package:tempo/src/assistant/voice_command.dart';

AssistantStatus onStatus({
  String health = 'ok',
  DateTime? resetAt,
  int left = 100,
}) => AssistantStatus(
  enabled: true,
  provider: 'gemini',
  model: 'gemini-3.8-flash',
  health: health,
  resetAt: resetAt,
  messagesLeftToday: left,
  messageChars: 2000,
);

const offStatus = AssistantStatus(
  enabled: false,
  health: 'off',
  messagesLeftToday: 0,
  messageChars: 2000,
);

const testConsent = AssistantConsent(
  version: 1,
  recipient: 'Google',
  text: 'To answer, the assistant sends your messages to Google.',
  sent: ['What you type to the assistant.'],
  notSent: ['Your music files or any audio.'],
  summary:
      "Your messages go to Google's Gemini model to get an answer. Your music, "
      'covers, files and account stay on your server.',
  sentShort:
      'Your messages, details of tracks it looks up, what is playing, and '
      'your listening history when you ask.',
  notSentShort:
      'Music files or audio, cover art, file names and folders, passwords, '
      "keys, other people's chats.",
  warning:
      "On Google's free tier, Google may use what it receives, and people at "
      'Google may read it. Do not type anything you would not want Google to '
      'read.',
);

AssistantCard card(int id, {String? title, String album = 'Album'}) =>
    AssistantCard(
      id: id,
      title: title ?? 'Song $id',
      artist: 'Artist',
      album: album,
      seconds: 200,
    );

/// What the server's command reader answers for a song.
VoiceResolution songResolution({
  int id = 7,
  String name = 'Munbe Vaa',
  String artist = 'A. R. Rahman',
  bool confident = true,
  int confidence = 100,
  int runnerUp = 0,
}) => VoiceResolution(
  action: VoiceAction.playSong,
  confident: confident,
  confidence: confidence,
  runnerUp: runnerUp,
  name: name,
  subtitle: artist,
  tracks: [
    AssistantCard(
      id: id,
      title: name,
      artist: artist,
      album: 'Sillunu Oru Kaadhal',
      seconds: 300,
    ),
  ],
  total: 1,
);

/// What the server's command reader answers when two or three songs are as
/// near as each other: the songs to ask about, best first.
VoiceResolution chooseResolution({
  List<AssistantCard>? songs,
  PlayMode mode = PlayMode.replace,
  bool shuffle = false,
}) {
  final tracks =
      songs ??
      [
        card(7, title: 'Netru Aval Irundhaal'),
        card(8, title: 'Netru Illatha Maatram'),
      ];
  return VoiceResolution(
    action: VoiceAction.chooseSong,
    confident: false,
    confidence: 85,
    runnerUp: 84,
    mode: mode,
    shuffle: shuffle,
    tracks: tracks,
    total: tracks.length,
  );
}

/// One chat call the test drives by hand.
class FakeChat {
  FakeChat(this.request) {
    controller = StreamController<AssistantEvent>(
      onCancel: () => canceled = true,
    );
  }

  final ChatRequest request;
  late final StreamController<AssistantEvent> controller;
  bool canceled = false;

  /// Words that arrive after the connection was dropped go nowhere, as they
  /// would on a real socket.
  void emit(AssistantEvent event) {
    if (!controller.isClosed) controller.add(event);
  }

  /// Ends the stream the way the server does after done or error.
  Future<void> finish() => controller.close();

  /// The stream dies without done or error, as when the connection drops.
  void drop() => controller.addError(Exception('connection lost'));

  Future<void> say(String text) async {
    emit(DeltaEvent(text));
    await Future<void>.delayed(Duration.zero);
  }
}

/// A scripted assistant server, with no network.
class FakeAssistantBackend implements AssistantBackend {
  /// What status() returns, or throws when it is an exception.
  Object statusResult = onStatus();
  Object consentResult = testConsent;
  int statusCalls = 0;
  int consentCalls = 0;

  /// When set, a chat call throws this before any stream opens.
  Object? chatError;

  /// When set, every chat call plays these events and ends.
  List<AssistantEvent> Function(ChatRequest request)? script;

  /// What resolveVoice answers for a sentence: a resolution, null for none, or
  /// an exception to throw. Without it nothing is a command.
  Object? Function(String text)? resolver;

  /// When set, resolveVoice and chat wait for it, as a slow server would.
  Completer<void>? resolveGate;
  Completer<void>? chatGate;

  /// The sentences the command reader was asked about.
  final List<String> resolved = [];

  /// For each sentence in [resolved], whether it was said in voice mode.
  final List<bool> resolvedVoice = [];

  /// What chats() lists, or throws when it is an exception.
  Object chatList = const <ChatSummary>[];

  /// What storedChat(id) returns, by id, or throws when it is an exception.
  final Map<int, Object> storedChats = {};
  final List<int> openedChats = [];

  final List<ChatRequest> requests = [];
  final List<FakeChat> calls = [];

  FakeChat get last => calls.last;

  @override
  Future<AssistantStatus> status() async {
    statusCalls++;
    final r = statusResult;
    if (r is AssistantStatus) return r;
    throw r;
  }

  @override
  Future<AssistantConsent> consent() async {
    consentCalls++;
    final r = consentResult;
    if (r is AssistantConsent) return r;
    throw r;
  }

  @override
  Future<VoiceResolution?> resolveVoice(
    String text, {
    bool voice = false,
  }) async {
    resolved.add(text);
    resolvedVoice.add(voice);
    await resolveGate?.future;
    final answer = resolver?.call(text);
    if (answer == null || answer is VoiceResolution) {
      return answer as VoiceResolution?;
    }
    throw answer;
  }

  @override
  Future<List<ChatSummary>> chats() async {
    final r = chatList;
    if (r is List<ChatSummary>) return r;
    throw r;
  }

  @override
  Future<StoredChat> storedChat(int id) async {
    openedChats.add(id);
    final r = storedChats[id];
    if (r is StoredChat) return r;
    throw r ?? StateError('no stored chat $id');
  }

  @override
  Future<ChatCall> chat(ChatRequest request) async {
    requests.add(request);
    await chatGate?.future;
    final error = chatError;
    if (error != null) throw error;
    final call = FakeChat(request);
    calls.add(call);
    final play = script;
    if (play != null) {
      scheduleMicrotask(() async {
        for (final event in play(request)) {
          if (call.controller.isClosed || call.canceled) return;
          call.emit(event);
          await Future<void>.delayed(Duration.zero);
        }
        if (!call.controller.isClosed) await call.finish();
      });
    }
    return ChatCall(call.controller.stream, () {
      call.canceled = true;
      if (!call.controller.isClosed) call.controller.close();
    });
  }
}
