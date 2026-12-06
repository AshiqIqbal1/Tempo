import 'package:flutter/foundation.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/calls/call_prompt.dart';

enum ChatRole { user, assistant }

/// How the screen should treat an error.
enum ChatErrorKind {
  /// The phone or the server cannot be reached.
  offline,

  /// The model or the assistant is not answering right now.
  unavailable,

  /// A limit is used up until a time: the free model day, or the messages.
  limit,

  /// Too many messages at once, or the server is busy: a short wait.
  busy,

  generic,
}

class ChatError {
  const ChatError({
    required this.kind,
    required this.message,
    this.code = '',
    this.retryable = false,
    this.retryAfter,
    this.resetAt,
  });

  final ChatErrorKind kind;
  final String message;

  /// The server's code, such as `quota_exhausted`; empty for local errors.
  final String code;
  final bool retryable;
  final Duration? retryAfter;

  /// When a used up limit comes back, in UTC.
  final DateTime? resetAt;
}

/// A limit that is used up, and when it ends.
@immutable
class LimitNotice {
  const LimitNotice({required this.message, this.resetAt});

  final String message;
  final DateTime? resetAt;

  bool expiredAt(DateTime now) => resetAt != null && !now.isBefore(resetAt!);
}

/// Tracks under a reply: the ones the assistant started, or what it found.
class CardsBlock {
  const CardsBlock({
    required this.kind,
    required this.items,
    required this.total,
  });

  final CardsKind kind;
  final List<AssistantCard> items;
  final int total;
}

/// The assistant asks which one was meant. Each item is a card with a reason.
@immutable
class ChoicesBlock {
  const ChoicesBlock({required this.question, required this.items});

  final String question;
  final List<AssistantChoice> items;
}

/// What was asked for is not in the library, and the nearest matches there are.
@immutable
class MissingBlock {
  const MissingBlock({required this.query, required this.closest});

  final String query;
  final List<AssistantCard> closest;
}

/// One thing the assistant did to the player, shown under its reply.
@immutable
class ActionNote {
  const ActionNote({
    required this.actionId,
    required this.label,
    required this.ok,
    this.undone = false,
  });

  final String actionId;
  final String label;
  final bool ok;
  final bool undone;

  ActionNote copyWith({bool? undone}) => ActionNote(
    actionId: actionId,
    label: label,
    ok: ok,
    undone: undone ?? this.undone,
  );
}

enum DraftStatus { pending, saving, saved, failed, discarded }

/// A playlist the assistant drafted. It is saved only when the person taps
/// Save.
@immutable
class DraftCard {
  const DraftCard({
    required this.draftId,
    required this.name,
    this.description,
    required this.tracks,
    required this.count,
    this.status = DraftStatus.pending,
    this.error,
    this.playlistId,
    this.added = 0,
  });

  final String draftId;
  final String name;
  final String? description;
  final List<AssistantCard> tracks;
  final int count;
  final DraftStatus status;
  final String? error;

  /// The playlist made for this draft, once it exists, so a retry adds to it
  /// instead of making another.
  final int? playlistId;

  /// How many tracks are in the playlist so far.
  final int added;

  DraftCard copyWith({
    DraftStatus? status,
    String? error,
    bool clearError = false,
    int? playlistId,
    int? added,
  }) => DraftCard(
    draftId: draftId,
    name: name,
    description: description,
    tracks: tracks,
    count: count,
    status: status ?? this.status,
    error: clearError ? null : error ?? this.error,
    playlistId: playlistId ?? this.playlistId,
    added: added ?? this.added,
  );
}

@immutable
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.role,
    this.text = '',
    this.steps = const [],
    this.cards = const [],
    this.drafts = const [],
    this.actions = const [],
    this.choices,
    this.missing,
    this.error,
    this.finished = true,
    this.voice = false,
  });

  final int id;
  final ChatRole role;

  /// Plain text. The model's words are never read as markup.
  final String text;

  /// What the assistant did and is doing, while it works, oldest first. The
  /// last is the step it is on now; the ones before it are done.
  final List<String> steps;

  /// The step it is on now, or null.
  String? get step => steps.isEmpty ? null : steps.last;
  final List<CardsBlock> cards;
  final List<DraftCard> drafts;
  final List<ActionNote> actions;

  /// A question to the person, with the candidates as cards.
  final ChoicesBlock? choices;

  /// A song that is not in the library, with the nearest matches.
  final MissingBlock? missing;
  final ChatError? error;
  final bool finished;

  /// Said aloud in voice mode rather than typed.
  final bool voice;

  /// [step] adds a step after the ones so far, unless it repeats the last.
  /// [clearStep] drops them all.
  ChatMessage copyWith({
    String? text,
    String? step,
    bool clearStep = false,
    List<CardsBlock>? cards,
    List<DraftCard>? drafts,
    List<ActionNote>? actions,
    ChoicesBlock? choices,
    MissingBlock? missing,
    ChatError? error,
    bool? finished,
  }) => ChatMessage(
    id: id,
    role: role,
    text: text ?? this.text,
    steps: clearStep
        ? const []
        : step == null || step == this.step
        ? steps
        : [...steps, step],
    cards: cards ?? this.cards,
    drafts: drafts ?? this.drafts,
    actions: actions ?? this.actions,
    choices: choices ?? this.choices,
    missing: missing ?? this.missing,
    error: error ?? this.error,
    finished: finished ?? this.finished,
    voice: voice,
  );
}

@immutable
class ChatState {
  const ChatState({
    this.messages = const [],
    this.busy = false,
    this.conversationId,
    this.turns = 0,
    this.offline = false,
    this.limit,
    this.undoableId,
    this.callPrompt,
  });

  final List<ChatMessage> messages;

  /// A message is being answered.
  final bool busy;
  final int? conversationId;

  /// How many turns the conversation has.
  final int turns;

  /// The phone or the server cannot be reached.
  final bool offline;
  final LimitNotice? limit;

  /// The action that Undo would undo.
  final String? undoableId;

  /// The question a call is waiting on ("Call Mum, mobile?"), or null. It is
  /// shown under the message [CallPrompt.messageId], lives in memory only, and
  /// goes with the chat. It holds a name and a number: it is never sent
  /// anywhere.
  final CallPrompt? callPrompt;

  /// The conversation is long enough that a new one is a good idea.
  bool get suggestNewChat => turns >= 12;

  /// Free text cannot be sent. Pause, Next, Previous and Shuffle still can.
  bool get freeTextBlocked => offline || limit != null;

  bool freeTextBlockedAt(DateTime now) =>
      offline || (limit != null && !limit!.expiredAt(now));

  ChatState copyWith({
    List<ChatMessage>? messages,
    bool? busy,
    int? conversationId,
    bool clearConversation = false,
    int? turns,
    bool? offline,
    LimitNotice? limit,
    bool clearLimit = false,
    String? undoableId,
    bool clearUndoable = false,
    CallPrompt? callPrompt,
    bool clearCallPrompt = false,
  }) => ChatState(
    messages: messages ?? this.messages,
    busy: busy ?? this.busy,
    conversationId: clearConversation
        ? null
        : conversationId ?? this.conversationId,
    turns: turns ?? this.turns,
    offline: offline ?? this.offline,
    limit: clearLimit ? null : limit ?? this.limit,
    undoableId: clearUndoable ? null : undoableId ?? this.undoableId,
    callPrompt: clearCallPrompt ? null : callPrompt ?? this.callPrompt,
  );
}

enum TurnEnd {
  /// The reply finished.
  done,

  /// The turn failed; the thread has the error.
  failed,

  /// The person stopped it.
  canceled,

  /// Nothing was sent: the message was blank or another was running.
  rejected,

  /// A local command ran on the phone.
  local,

  /// The server read the sentence as a command, without the assistant, and
  /// the app did it.
  command,

  /// Two or three songs are as near as each other and the person is asked
  /// which. [TurnResult.reply] is the question, to show and say.
  songAsk,

  /// A call is being arranged on the phone and a question waits for the
  /// person (`ChatState.callPrompt`). [TurnResult.reply] is the question, to
  /// show and say. Nothing was sent to the server.
  callAsk,

  /// The phone's dialer was opened. [TurnResult.reply] says for whom. Nothing
  /// was sent to the server.
  callOpened,

  /// A call sentence was answered on the phone and the call is over: nobody
  /// found, an error, or a cancel. [TurnResult.reply] is the sentence.
  /// Nothing was sent to the server.
  callEnded,
}

class TurnResult {
  const TurnResult(
    this.end, {
    this.reply = '',
    this.error,
    this.startedPlayback = false,
    this.undoId,
  });

  const TurnResult.rejected() : this(TurnEnd.rejected);

  final TurnEnd end;

  /// What the assistant said.
  final String reply;
  final ChatError? error;

  /// An action of this turn started music.
  final bool startedPlayback;

  /// The action that Undo takes back, when this turn did one that can be.
  final String? undoId;
}
