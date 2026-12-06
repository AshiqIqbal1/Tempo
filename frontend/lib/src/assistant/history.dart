import 'package:flutter/foundation.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/models/json.dart';

/// One earlier chat, as `GET /api/v1/assistant/chats` lists it.
@immutable
class ChatSummary {
  const ChatSummary({
    required this.id,
    required this.title,
    required this.updatedAt,
    required this.turns,
  });

  final int id;

  /// The first thing that was asked, shortened by the server.
  final String title;

  /// When the chat was last used, in UTC.
  final DateTime updatedAt;

  /// How many questions the chat holds.
  final int turns;

  static ChatSummary? tryParse(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final id = readInt(json, 'id');
    final at = json['updated_at'];
    if (id == null || id <= 0 || at is! String) return null;
    final when = DateTime.tryParse(at)?.toUtc();
    if (when == null) return null;
    return ChatSummary(
      id: id,
      title: readString(json, 'title', 'Chat'),
      updatedAt: when,
      turns: readInt(json, 'turns') ?? 0,
    );
  }
}

/// One side of a stored turn: what was asked, or what the assistant said. The
/// server keeps the words only, so cards and Undo do not come back.
@immutable
class StoredMessage {
  const StoredMessage({required this.role, required this.text});

  final ChatRole role;
  final String text;

  static StoredMessage? tryParse(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final role = switch (json['role']) {
      'user' => ChatRole.user,
      'assistant' => ChatRole.assistant,
      _ => null,
    };
    final text = json['text'];
    if (role == null || text is! String) return null;
    return StoredMessage(role: role, text: text);
  }
}

/// One earlier chat with its words, as `GET /api/v1/assistant/chats/{id}`
/// returns it.
@immutable
class StoredChat {
  const StoredChat({
    required this.id,
    required this.title,
    required this.turns,
    required this.messages,
  });

  final int id;
  final String title;
  final int turns;
  final List<StoredMessage> messages;

  static StoredChat? tryParse(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final id = readInt(json, 'id');
    if (id == null || id <= 0) return null;
    final messages = json['messages'];
    return StoredChat(
      id: id,
      title: readString(json, 'title', 'Chat'),
      turns: readInt(json, 'turns') ?? 0,
      messages: messages is List
          ? [for (final m in messages) ?StoredMessage.tryParse(m)]
          : const [],
    );
  }
}
