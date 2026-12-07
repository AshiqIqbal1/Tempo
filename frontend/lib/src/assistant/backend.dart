import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/history.dart';
import 'package:tempo/src/assistant/request.dart';
import 'package:tempo/src/assistant/status.dart';
import 'package:tempo/src/assistant/voice_command.dart';

/// An open chat answer: its events, and the way to stop it.
class ChatCall {
  const ChatCall(this.events, this.cancel);

  final Stream<AssistantEvent> events;

  /// Drops the connection, so the server stops asking the model.
  final void Function() cancel;
}

/// The assistant's side of the server. Screens and controllers use this, and
/// tests replace it.
abstract class AssistantBackend {
  Future<AssistantStatus> status();

  Future<AssistantConsent> consent();

  /// Sends [request] and opens the answer. A refusal before the stream opens
  /// (the daily limit, a bad request) is thrown.
  Future<ChatCall> chat(ChatRequest request);

  /// Asks the server whether [text] is a command it can read without the
  /// model ("play munbe vaa", "add this to gym"). Null means it is not, and the
  /// text is for the assistant. It never uses the model, so it is quick and has
  /// no daily limit.
  ///
  /// [voice] is true only for a sentence said in voice mode, where the server
  /// may also read a bare song title ("hey mister minor") as a request to play
  /// it. Typed chat and the chat page's microphone button never set it.
  Future<VoiceResolution?> resolveVoice(String text, {bool voice = false});

  /// The person's earlier chats, newest first.
  Future<List<ChatSummary>> chats();

  /// One earlier chat with its words, to open it and carry on.
  Future<StoredChat> storedChat(int id);
}

/// [AssistantBackend] over the session's [ApiClient].
class AssistantApi implements AssistantBackend {
  AssistantApi(this._api);

  final ApiClient _api;

  static const _base = '/api/v1/assistant';

  @override
  Future<AssistantStatus> status() async {
    final status = AssistantStatus.tryParse(
      await _api.getJson('$_base/status'),
    );
    if (status == null) throw const BadResponseException();
    return status;
  }

  @override
  Future<AssistantConsent> consent() async {
    final consent = AssistantConsent.tryParse(
      await _api.getJson('$_base/consent'),
    );
    if (consent == null) throw const BadResponseException();
    return consent;
  }

  @override
  Future<ChatCall> chat(ChatRequest request) async {
    final stream = await _api.postStream('$_base/chat', request.toJson());
    return ChatCall(assistantEvents(stream.bytes), stream.cancel);
  }

  @override
  Future<VoiceResolution?> resolveVoice(
    String text, {
    bool voice = false,
  }) async => VoiceResolution.tryParse(
    await _api.postJson('/api/v1/voice/resolve', {
      'text': text,
      if (voice) 'voice': true,
    }),
  );

  @override
  Future<List<ChatSummary>> chats() async {
    final json = await _api.getJson('$_base/chats');
    final items = json is Map<String, dynamic> ? json['items'] : null;
    if (items is! List) throw const BadResponseException();
    return [for (final item in items) ?ChatSummary.tryParse(item)];
  }

  @override
  Future<StoredChat> storedChat(int id) async {
    final chat = StoredChat.tryParse(await _api.getJson('$_base/chats/$id'));
    if (chat == null) throw const BadResponseException();
    return chat;
  }
}
