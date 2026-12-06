import 'dart:convert';

import 'package:tempo/src/assistant/sse.dart';
import 'package:tempo/src/models/json.dart';
import 'package:tempo/src/models/track.dart';

/// A track as the assistant's cards carry it.
class AssistantCard {
  const AssistantCard({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    this.year,
    this.seconds,
  });

  final int id;
  final String title;
  final String artist;
  final String album;
  final int? year;
  final int? seconds;

  /// The card, or null when it has no usable id.
  static AssistantCard? tryParse(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final id = readInt(json, 'id');
    if (id == null) return null;
    final year = readInt(json, 'year');
    final seconds = readInt(json, 'seconds');
    return AssistantCard(
      id: id,
      title: readString(json, 'title', 'Unknown Title'),
      artist: readString(json, 'artist', 'Unknown Artist'),
      album: readString(json, 'album', 'Unknown Album'),
      year: year == null || year <= 0 ? null : year,
      seconds: seconds == null || seconds <= 0 ? null : seconds,
    );
  }

  /// The track to hand to the player. A card has no cover colour, so the
  /// accent is the app's fallback until the library shows the track.
  TrackModel toTrack() => TrackModel(
    id: id,
    title: title,
    artist: artist,
    album: album,
    duration: (seconds ?? 0).toDouble(),
  );

  static List<AssistantCard> parseList(Object? json) => json is List
      ? [for (final item in json) ?AssistantCard.tryParse(item)]
      : const [];
}

/// One thing the assistant asks the person to pick between: a song, or an album
/// by the first of its songs, and why it might be the one.
class AssistantChoice {
  const AssistantChoice({
    required this.card,
    required this.reason,
    this.album = false,
    this.tracks = const [],
  });

  /// The song, or for an album its first song, which also gives the cover.
  final AssistantCard card;

  /// Why this one may be what was meant: "You played it last".
  final String reason;

  /// The choice is a whole album: its songs are in [tracks].
  final bool album;

  /// What Play plays for an album. Empty for a song.
  final List<AssistantCard> tracks;

  /// What Play hands to the player.
  List<AssistantCard> get playable =>
      album && tracks.isNotEmpty ? tracks : [card];

  static AssistantChoice? tryParse(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final card = AssistantCard.tryParse(json);
    if (card == null) return null;
    final reason = json['reason'];
    return AssistantChoice(
      card: card,
      reason: reason is String ? reason.trim() : '',
      album: json['kind'] == 'album',
      tracks: AssistantCard.parseList(json['tracks']),
    );
  }

  static List<AssistantChoice> parseList(Object? json) => json is List
      ? [for (final item in json) ?AssistantChoice.tryParse(item)]
      : const [];
}

/// One event of the chat stream.
sealed class AssistantEvent {
  const AssistantEvent();
}

/// What the assistant is doing, for the step line.
final class StatusEvent extends AssistantEvent {
  const StatusEvent({required this.step, this.tool, required this.text});

  /// `thinking` or `tool`.
  final String step;
  final String? tool;
  final String text;
}

/// A piece of the reply, as plain text.
final class DeltaEvent extends AssistantEvent {
  const DeltaEvent(this.text);

  final String text;
}

enum CardsKind {
  /// The tracks the assistant started.
  played,

  /// What its last lookup found.
  results,
}

/// Tracks to show under the reply.
final class CardsEvent extends AssistantEvent {
  const CardsEvent({
    required this.kind,
    required this.items,
    required this.total,
  });

  final CardsKind kind;
  final List<AssistantCard> items;

  /// How many the lookup found, which may be more than [items] holds.
  final int total;
}

/// The assistant is not sure which song or album was meant, and asks the
/// person to pick one.
final class ChoicesEvent extends AssistantEvent {
  const ChoicesEvent({required this.question, required this.items});

  /// The question, in words; empty when the reply already asks it.
  final String question;
  final List<AssistantChoice> items;
}

/// What was asked for is not in the library. [closest] are the nearest
/// matches the library does have, possibly none.
final class MissingEvent extends AssistantEvent {
  const MissingEvent({required this.query, required this.closest});

  /// What was looked for, as the assistant searched it.
  final String query;
  final List<AssistantCard> closest;
}

/// The assistant asks the app to act. The app owns the queue and does each
/// [actionId] once.
sealed class AssistantAction extends AssistantEvent {
  const AssistantAction(this.actionId);

  final String actionId;
}

enum PlayMode {
  /// Start these now, replacing the queue.
  replace,

  /// Put them after the current track.
  next,

  /// Add them to the end of the queue.
  append,
}

final class PlayAction extends AssistantAction {
  const PlayAction(
    super.actionId, {
    required this.tracks,
    this.mode = PlayMode.replace,
    this.shuffle = false,
  });

  final List<AssistantCard> tracks;
  final PlayMode mode;
  final bool shuffle;
}

enum ControlKind {
  pause('pause'),
  resume('resume'),
  next('next'),
  previous('previous'),
  stop('stop'),
  clearQueue('clear_queue'),
  seek('seek'),
  volumeUp('volume_up'),
  volumeDown('volume_down'),
  setVolume('set_volume'),
  shuffleOn('shuffle_on'),
  shuffleOff('shuffle_off'),
  repeatOff('repeat_off'),
  repeatAll('repeat_all'),
  repeatOne('repeat_one');

  const ControlKind(this.serverName);

  /// The name the server uses for it.
  final String serverName;

  static ControlKind? byServerName(Object? name) {
    for (final kind in values) {
      if (kind.serverName == name) return kind;
    }
    return null;
  }
}

final class ControlAction extends AssistantAction {
  const ControlAction(super.actionId, this.kind, {this.value});

  final ControlKind kind;

  /// Seconds for a seek, 0 to 100 for set_volume.
  final double? value;
}

/// An action this version of the app cannot do. It is kept so the next
/// request can say it did not happen.
final class UnknownAction extends AssistantAction {
  const UnknownAction(super.actionId, this.type);

  final String type;
}

/// A playlist draft. Nothing is saved until the person taps Save.
final class ConfirmEvent extends AssistantEvent {
  const ConfirmEvent({
    required this.draftId,
    required this.name,
    this.description,
    required this.tracks,
    required this.count,
  });

  final String draftId;
  final String name;
  final String? description;
  final List<AssistantCard> tracks;
  final int count;
}

/// The turn worked and is over.
final class DoneEvent extends AssistantEvent {
  const DoneEvent({required this.conversationId, required this.turns});

  final int conversationId;
  final int turns;
}

/// The turn failed and is over.
final class ErrorEvent extends AssistantEvent {
  const ErrorEvent({
    required this.code,
    required this.message,
    this.retryable = false,
    this.retryAfter,
    this.resetAt,
  });

  final String code;
  final String message;
  final bool retryable;
  final Duration? retryAfter;

  /// When a used up limit comes back, in UTC.
  final DateTime? resetAt;
}

/// The event in [frame], or null for one this app does not know or cannot
/// read. Unknown events are skipped so the server can add new ones.
AssistantEvent? parseAssistantEvent(SseFrame frame) {
  final Object? decoded;
  try {
    decoded = jsonDecode(frame.data);
  } on FormatException {
    return null;
  }
  if (decoded is! Map<String, dynamic>) return null;
  final json = decoded;
  switch (frame.event) {
    case 'status':
      final tool = json['tool'];
      return StatusEvent(
        step: readString(json, 'step', 'thinking'),
        tool: tool is String && tool.isNotEmpty ? tool : null,
        text: readString(json, 'text', 'Thinking'),
      );
    case 'delta':
      final text = json['text'];
      return text is String && text.isNotEmpty ? DeltaEvent(text) : null;
    case 'cards':
      return CardsEvent(
        kind: json['kind'] == 'played' ? CardsKind.played : CardsKind.results,
        items: AssistantCard.parseList(json['items']),
        total: readInt(json, 'total') ?? 0,
      );
    case 'choices':
      final items = AssistantChoice.parseList(json['items']);
      if (items.isEmpty) return null;
      return ChoicesEvent(
        question: readString(json, 'question', ''),
        items: items,
      );
    case 'missing':
      return MissingEvent(
        query: readString(json, 'query', ''),
        closest: AssistantCard.parseList(json['closest']),
      );
    case 'action':
      return _parseAction(json);
    case 'confirm':
      final draftId = json['draft_id'];
      if (draftId is! String || draftId.isEmpty) return null;
      final tracks = AssistantCard.parseList(json['tracks']);
      final description = json['description'];
      return ConfirmEvent(
        draftId: draftId,
        name: readString(json, 'name', 'Untitled playlist'),
        description: description is String && description.trim().isNotEmpty
            ? description
            : null,
        tracks: tracks,
        count: readInt(json, 'count') ?? tracks.length,
      );
    case 'done':
      return DoneEvent(
        conversationId: readInt(json, 'conversation_id') ?? 0,
        turns: readInt(json, 'turns') ?? 0,
      );
    case 'error':
      final after = readInt(json, 'retry_after_seconds');
      final reset = json['reset_at'];
      return ErrorEvent(
        code: readString(json, 'code', 'error'),
        message: readString(
          json,
          'message',
          'The assistant could not answer. Try again.',
        ),
        retryable: json['retryable'] == true,
        retryAfter: after == null || after <= 0
            ? null
            : Duration(seconds: after),
        resetAt: reset is String ? DateTime.tryParse(reset)?.toUtc() : null,
      );
  }
  return null;
}

AssistantAction? _parseAction(Map<String, dynamic> json) {
  final id = json['action_id'];
  if (id is! String || id.isEmpty) return null;
  final type = json['type'];
  if (type == 'play') {
    final mode = switch (json['mode']) {
      null || 'replace' => PlayMode.replace,
      'next' => PlayMode.next,
      'append' => PlayMode.append,
      _ => null,
    };
    if (mode == null) return UnknownAction(id, 'play');
    return PlayAction(
      id,
      tracks: AssistantCard.parseList(json['tracks']),
      mode: mode,
      shuffle: json['shuffle'] == true,
    );
  }
  if (type == 'control') {
    final kind = ControlKind.byServerName(json['action']);
    if (kind == null) return UnknownAction(id, 'control');
    final value = json['value'];
    return ControlAction(
      id,
      kind,
      value: value is num && value.isFinite ? value.toDouble() : null,
    );
  }
  return UnknownAction(id, type is String ? type : 'unknown');
}

/// The events of a chat response body, as they arrive.
Stream<AssistantEvent> assistantEvents(Stream<List<int>> bytes) async* {
  await for (final frame in sseFrames(bytes)) {
    final event = parseAssistantEvent(frame);
    if (event != null) yield event;
  }
}
