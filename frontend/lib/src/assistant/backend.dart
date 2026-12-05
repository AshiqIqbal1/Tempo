import 'package:tempo/src/api/api_client.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/request.dart';
import 'package:tempo/src/assistant/status.dart';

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
}
