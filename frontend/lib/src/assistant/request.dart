/// One message to the assistant. The user is the session's, never part of it.
class ChatRequest {
  const ChatRequest({
    required this.message,
    this.conversationId,
    this.voice = false,
    this.nowPlaying,
    this.failedActions = const [],
  });

  final String message;

  /// The conversation to continue, or null to start one.
  final int? conversationId;

  /// The reply will be spoken, so it should be one or two short sentences.
  final bool voice;
  final NowPlaying? nowPlaying;

  /// Actions of earlier turns that did not happen.
  final List<FailedAction> failedActions;

  /// Only the fields the server accepts: it refuses any other.
  Map<String, Object?> toJson() => {
    'message': message,
    if (conversationId != null && conversationId! > 0)
      'conversation_id': conversationId,
    if (voice) 'voice': true,
    if (nowPlaying != null) 'now_playing': nowPlaying!.toJson(),
    if (failedActions.isNotEmpty)
      'failed_actions': [for (final f in failedActions) f.toJson()],
  };
}

/// What the player is doing, as the server wants to hear it.
class NowPlaying {
  const NowPlaying({
    required this.state,
    this.trackId,
    this.positionSeconds,
    this.queueIds = const [],
    this.queueLength,
    this.repeat,
    this.shuffle,
    this.volume,
  });

  /// `playing`, `paused` or `stopped`.
  final String state;
  final int? trackId;
  final double? positionSeconds;
  final List<int> queueIds;
  final int? queueLength;

  /// `off`, `all` or `one`.
  final String? repeat;
  final bool? shuffle;

  /// 0 to 100.
  final int? volume;

  Map<String, Object?> toJson() => {
    'state': state,
    if (trackId != null) 'track_id': trackId,
    if (positionSeconds != null) 'position_seconds': positionSeconds,
    if (queueIds.isNotEmpty) 'queue_ids': queueIds,
    if (queueLength != null) 'queue_length': queueLength,
    if (repeat != null) 'repeat': repeat,
    if (shuffle != null) 'shuffle': shuffle,
    if (volume != null) 'volume': volume,
  };
}

/// An action the app was asked for and could not do.
class FailedAction {
  const FailedAction({required this.actionId, required this.type, this.reason});

  final String actionId;
  final String type;
  final String? reason;

  Map<String, Object?> toJson() => {
    'action_id': actionId,
    'type': type,
    if (reason != null && reason!.isNotEmpty) 'reason': reason,
  };
}
