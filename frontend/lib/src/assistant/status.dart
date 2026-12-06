import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/models/json.dart';

/// What `GET /api/v1/assistant/status` says about the assistant.
class AssistantStatus {
  const AssistantStatus({
    required this.enabled,
    required this.health,
    required this.messagesLeftToday,
    required this.messageChars,
    this.provider,
    this.model,
    this.resetAt,
  });

  final bool enabled;
  final String? provider;
  final String? model;

  /// `ok`, `quota_exhausted` (the day's calls are used up) or `off`.
  final String health;

  /// When a used up day ends, in UTC.
  final DateTime? resetAt;

  /// What the person may still send in the next 24 hours.
  final int messagesLeftToday;

  /// The longest message the server takes.
  final int messageChars;

  /// The assistant is set up and switched on. A used up day still counts: the
  /// tab stays and says when it comes back.
  bool get isOn => enabled && health != 'off';

  bool get quotaExhausted => health == 'quota_exhausted';

  static const defaultMessageChars = 2000;

  static AssistantStatus? tryParse(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final limits = json['limits'];
    final reset = json['reset_at'];
    final provider = json['provider'];
    final model = json['model'];
    return AssistantStatus(
      enabled: json['enabled'] == true,
      health: readString(json, 'health', 'off'),
      messagesLeftToday: readInt(json, 'messages_left_today') ?? 0,
      messageChars:
          (limits is Map<String, dynamic>
              ? readInt(limits, 'message_chars')
              : null) ??
          defaultMessageChars,
      provider: provider is String && provider.isNotEmpty ? provider : null,
      model: model is String && model.isNotEmpty ? model : null,
      resetAt: reset is String ? DateTime.tryParse(reset)?.toUtc() : null,
    );
  }
}

/// Whether the Assistant tab shows.
///
/// A fresh [status] decides. When there is none, a server without the
/// assistant (404) or with it unavailable (403, 503) hides it, and a call that
/// failed for any other reason (no network, a timeout, a server error) leaves
/// the tab as it last was, so going offline does not take away the local
/// commands. [lastKnown] is null the first time, which is hidden.
bool assistantTabVisible({
  AssistantStatus? status,
  Object? error,
  bool? lastKnown,
}) {
  if (status != null) return status.isOn;
  if (error is HttpStatusException &&
      (error.statusCode == 404 ||
          error.statusCode == 403 ||
          error.statusCode == 503)) {
    return false;
  }
  return lastKnown ?? false;
}

/// The text shown before the first use.
///
/// The screen opens with the short note ([summary], the [sentShort] and
/// [notSentShort] lines, the [warning]); the full [text] and the two lists
/// sit behind "Read the full note". A server from before the short note sends
/// none of those four, and the screen then falls back to what it has.
class AssistantConsent {
  const AssistantConsent({
    required this.version,
    required this.recipient,
    required this.text,
    required this.sent,
    required this.notSent,
    this.summary,
    this.warning,
    this.sentShort,
    this.notSentShort,
  });

  /// Changes when the server changes what it says, so it is asked again.
  final int version;
  final String recipient;
  final String text;
  final List<String> sent;
  final List<String> notSent;

  /// One plain sentence on where the messages go. Null from an older server.
  final String? summary;

  /// What to watch out for, such as a free tier that may be read. Null when
  /// the server has nothing to warn about.
  final String? warning;

  /// One line for what is sent and one for what never is. Null from an older
  /// server, which leaves only the full lists.
  final String? sentShort;
  final String? notSentShort;

  static AssistantConsent? tryParse(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final text = json['text'];
    if (text is! String || text.trim().isEmpty) return null;
    List<String> strings(Object? v) => v is List
        ? [
            for (final item in v)
              if (item is String && item.trim().isNotEmpty) item,
          ]
        : const [];
    String? line(String key) {
      final v = json[key];
      return v is String && v.trim().isNotEmpty ? v : null;
    }

    return AssistantConsent(
      version: readInt(json, 'version') ?? 1,
      recipient: readString(json, 'recipient', 'the model service'),
      text: text,
      sent: strings(json['sent']),
      notSent: strings(json['not_sent']),
      summary: line('summary'),
      warning: line('warning'),
      sentShort: line('sent_short'),
      notSentShort: line('not_sent_short'),
    );
  }
}

/// Whether the consent screen must be shown: nothing accepted yet, or the
/// server's text is newer than the one that was accepted.
bool needsConsent({required int? accepted, required int current}) =>
    accepted == null || accepted < current;
