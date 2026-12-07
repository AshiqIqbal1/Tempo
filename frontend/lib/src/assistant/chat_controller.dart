import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/backend.dart';
import 'package:tempo/src/assistant/call_providers.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/command_runner.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/history.dart';
import 'package:tempo/src/assistant/local_commands.dart';
import 'package:tempo/src/assistant/playback.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/request.dart';
import 'package:tempo/src/assistant/song_question.dart';
import 'package:tempo/src/assistant/voice_command.dart';
import 'package:tempo/src/calls/call_answer.dart';
import 'package:tempo/src/calls/call_phrase.dart';
import 'package:tempo/src/calls/call_prompt.dart';
import 'package:tempo/src/calls/call_runner.dart';
import 'package:tempo/src/data/providers.dart';

final chatControllerProvider = NotifierProvider<ChatController, ChatState>(
  ChatController.new,
);

/// The conversation with the assistant: sends messages, reads the streamed
/// reply, runs the actions it asks for on the player, and keeps the thread.
///
/// One turn runs at a time. A local command (pause, next, previous, shuffle)
/// never leaves the phone. A sentence that starts with a call verb ("call
/// Mum") is answered on the phone too: the contacts are matched there, the
/// person is asked, and the dialer is opened, and neither the name nor the
/// sentence is sent to the server or the assistant, whether or not anyone
/// has that name. After that the server reads the sentence as a command it
/// knows ("play munbe vaa", "add this to gym") without the model, and only
/// what it does not know goes on to the assistant.
class ChatController extends Notifier<ChatState> {
  int _nextMessageId = 1;
  int _localCommands = 0;
  int _voiceCommands = 0;

  // Counts the times the thread was replaced (New chat, an earlier chat
  // opened), so a turn that was stopped for it cannot write into the new one.
  int _thread = 0;

  // Takes back a change to a playlist, by the id of the command that made it.
  // A change to the player is taken back by the executor.
  final Map<String, Future<bool> Function()> _undoers = {};

  // "Did you mean A or B?" while it waits for the person to pick. The next
  // sentence is read as the answer, on the phone, and is not sent anywhere.
  SongQuestion? _songQuestion;
  ChatCall? _call;
  bool _cancelRequested = false;
  bool _disposed = false;
  String? _lastText;
  bool _lastVoice = false;

  // Arranges a call on the phone. A new one is made each time the chat is
  // built, so a question about a call never outlives the account it was for.
  late CallRunner _calls;

  // Counts the times a call was dropped or the chat replaced, so a step that
  // was still running cannot show its answer or open the dialer afterwards.
  int _callEpoch = 0;
  int _buildGen = 0;
  bool _callBusy = false;
  int _callNotes = 0;

  /// A wait this long or longer is a limit used up, not a pause.
  static const _limitWait = Duration(hours: 1);

  @override
  ChatState build() {
    _disposed = false;
    // Another account or server starts an empty chat.
    ref.watch(assistantScopeProvider);
    ref.listen<AsyncValue<bool>>(deviceOfflineProvider, (_, next) {
      final off = next.valueOrNull;
      if (off == null || _disposed) return;
      if (off != state.offline) state = state.copyWith(offline: off);
    });
    _callBusy = false;
    _buildGen++;
    _calls = _newCallRunner();
    ref.onDispose(() {
      _disposed = true;
      _call?.cancel();
      _resetCalls();
    });
    return const ChatState();
  }

  AssistantBackend get _backend => ref.read(assistantBackendProvider);
  PlaybackPort get _player => ref.read(playbackPortProvider);
  DateTime get _now => ref.read(assistantNowProvider)();

  // ---- sending ----

  /// Sends [text] and follows the reply until the turn is over.
  ///
  /// [onDelta] hears each piece of the reply as it arrives, for speech.
  /// [onBoundary] is called where the text pauses (a tool step, a card, the
  /// end), so a sentence still waiting for its end can be spoken.
  /// [onAnnounce] is given what a command is about to do ("Playing Munbe Vaa
  /// by A. R. Rahman.") and awaited before music starts, so it can be spoken
  /// first. It answers false when the person has talked over it, and nothing
  /// is started.
  ///
  /// [onStatus] hears the step the assistant is on ("Searching your library")
  /// and the tool behind it, null while it is only thinking.
  ///
  /// [beforeLaunch] is for a call sentence that is placed at once, with no
  /// question: see [confirmCall].
  Future<TurnResult> send(
    String text, {
    bool voice = false,
    void Function(String delta)? onDelta,
    void Function()? onBoundary,
    Future<bool> Function(String line)? onAnnounce,
    void Function(String text, String? tool)? onStatus,
    Future<void> Function()? beforeLaunch,
  }) async {
    final message = text.trim();
    if (message.isEmpty || state.busy) return const TurnResult.rejected();

    // A question about a call is waiting. What is said next is a reply to it
    // and is handled on the phone, whatever it is: a name in it must never
    // reach the server. Only a clearly new request drops the question and
    // goes on its way.
    final waiting = _calls.prompt;
    if (waiting != null) {
      final replied = _replyToCall(waiting, message, voice, beforeLaunch);
      if (replied != null) return replied;
      _dropCall();
    }

    // "Did you mean A or B?" is waiting. A pick plays that song and "none of
    // these" ends the question. Anything else drops it and goes on as the new
    // sentence it is, so the question never holds the person up.
    final asked = _songQuestion;
    if (asked != null) {
      _songQuestion = null;
      switch (readSongAnswer(message, asked.songs)) {
        case PickedSong(:final index):
          return _pickSong(asked, index, message, voice, onAnnounce);
        case NoSong():
          return _dropSongQuestion(message, voice);
        case NotAnAnswer():
          break;
      }
    }

    final local = matchLocalCommand(message);
    if (local != null) return _runLocal(message, local, voice);

    // The privacy-critical step: a call sentence is answered here, on the
    // phone, before anything below can send it to the server. It also comes
    // before the offline and limit checks, so it works with no network.
    final call = readCallPhrase(message);
    if (call != null) {
      return _callTurn(
        (id) => _calls.start(call, messageId: id, beforeLaunch: beforeLaunch),
        said: message,
        voice: voice,
      );
    }

    _lastText = message;
    _lastVoice = voice;
    final limit = state.limit;
    if (limit != null && limit.expiredAt(_now)) {
      state = state.copyWith(clearLimit: true);
    }
    _addMessage(
      ChatMessage(
        id: _nextMessageId++,
        role: ChatRole.user,
        text: message,
        voice: voice,
      ),
    );
    if (state.offline) return _refuse(_offlineError());
    // The server's command reader comes before the assistant, so a command
    // is quick and does not use the day's limit.
    final command = await _runCommand(message, voice, onAnnounce);
    if (command != null) return command;
    if (state.limit != null) return _refuse(_limitError(state.limit!));
    return _runTurn(message, voice, onDelta, onBoundary, onStatus);
  }

  /// Asks again with the words of the last message that failed.
  Future<TurnResult?> retry() async {
    final text = _lastText;
    if (text == null || state.busy) return null;
    final messages = [...state.messages];
    if (messages.isNotEmpty && messages.last.error != null) {
      messages.removeLast();
      if (messages.isNotEmpty && messages.last.role == ChatRole.user) {
        messages.removeLast();
      }
      state = state.copyWith(messages: messages);
    }
    return send(text, voice: _lastVoice);
  }

  /// Stops the turn that is running. What was said so far stays.
  void cancel() {
    if (!state.busy) return;
    if (_callBusy) {
      // A call step (reading the contacts) is running: abandon it. It dials
      // and shows nothing when it comes back.
      _resetCalls();
      _callBusy = false;
      state = state.copyWith(busy: false);
      return;
    }
    _cancelRequested = true;
    _call?.cancel();
  }

  /// Starts an empty chat. There is nothing left to undo in it, so the
  /// player's own Undo goes too.
  void newChat() {
    cancel();
    _resetCalls();
    _songQuestion = null;
    _thread++;
    _undoers.clear();
    ref.read(actionExecutorProvider).forgetUndo();
    _lastText = null;
    state = ChatState(offline: state.offline, limit: state.limit);
  }

  // ---- calls ----

  CallRunner _newCallRunner() => CallRunner(
    contacts: ref.read(contactsPortProvider),
    dialer: ref.read(dialerPortProvider),
    pauseMusic: _pauseForCall,
    resumeMusic: () => _player.resume(),
    promptRefused: () => ref.read(contactsPromptRefusedProvider),
    markRefused: () =>
        ref.read(contactsPromptRefusedProvider.notifier).state = true,
    placeDirectly: () => ref.read(assistantSettingsProvider).placeCallsDirectly,
    phoneAsked: () => ref.read(assistantStorageProvider).readPhoneAsked(),
    markPhoneAsked: () =>
        unawaited(ref.read(assistantStorageProvider).writePhoneAsked()),
    readTimeout: ref.read(assistantTimingsProvider).contactsRead,
  );

  /// Pauses the music just before the dialer opens, if it is playing. The
  /// music stays paused: the app cannot see the call end.
  Future<bool> _pauseForCall() async {
    final player = _player;
    if (!player.snapshot().playing) return false;
    await player.pause();
    return true;
  }

  /// The person tapped Call on "Call Mum, mobile?" (or, in voice mode, said
  /// yes). Pauses the music, opens the dialer with the number, and says so.
  /// A second tap on the same question is turned away.
  ///
  /// [beforeLaunch] is awaited after the music is paused and just before the
  /// dialer opens. Voice mode uses it to let go of the microphone and the
  /// audio, and to keep the music paused, before the phone app takes over.
  Future<TurnResult> confirmCall(
    int promptId, {
    Future<void> Function()? beforeLaunch,
  }) {
    final p = _calls.prompt;
    if (state.busy || p is! CallConfirm || p.id != promptId) {
      return Future.value(const TurnResult.rejected());
    }
    return _callTurn(
      (_) => _calls.confirm(promptId, beforeLaunch: beforeLaunch),
    );
  }

  /// The person tapped Continue on "To call someone I need to look in your
  /// contacts": asks Android for the permission and carries on with the same
  /// call.
  Future<TurnResult> continueCall(
    int promptId, {
    Future<void> Function()? beforeLaunch,
  }) {
    final p = _calls.prompt;
    if (state.busy || p is! CallExplain || p.id != promptId) {
      return Future.value(const TurnResult.rejected());
    }
    return _callTurn(
      (id) => _calls.continueCall(
        promptId,
        messageId: id,
        beforeLaunch: beforeLaunch,
      ),
    );
  }

  /// The person tapped Continue on "To ring people straight away I need
  /// permission to make phone calls": asks Android, then places the call, or
  /// opens the phone app when it is refused.
  Future<TurnResult> continuePhone(
    int promptId, {
    Future<void> Function()? beforeLaunch,
  }) {
    final p = _calls.prompt;
    if (state.busy || p is! CallPhoneExplain || p.id != promptId) {
      return Future.value(const TurnResult.rejected());
    }
    return _callTurn(
      (_) => _calls.continuePhone(promptId, beforeLaunch: beforeLaunch),
    );
  }

  /// The person chose card [index] of "Which John do you mean?" or "Which
  /// number ...?". A tap on a card is the confirmation, so it opens the
  /// dialer. With [thenConfirm] (a choice that was spoken) it asks "Call
  /// ...?" first.
  Future<TurnResult> chooseCall(
    int promptId,
    int index, {
    bool thenConfirm = false,
    Future<void> Function()? beforeLaunch,
  }) {
    final p = _calls.prompt;
    if (state.busy ||
        p is! CallChoose ||
        p.id != promptId ||
        index < 0 ||
        index >= p.options.length) {
      return Future.value(const TurnResult.rejected());
    }
    return _callTurn(
      (id) => _calls.choose(
        promptId,
        index,
        thenConfirm: thenConfirm,
        messageId: id,
        beforeLaunch: beforeLaunch,
      ),
    );
  }

  /// The person tapped Cancel, or left. Nothing is paused or dialed.
  TurnResult cancelCall() {
    if (state.busy) return const TurnResult.rejected();
    final out = _calls.cancel();
    if (out == null) return const TurnResult.rejected();
    return _showCall(out, _nextMessageId++);
  }

  /// The person tapped Open settings on "Contacts is off". False when that
  /// question is not waiting. The question leaves the screen at once, as it
  /// leaves the runner, so a call started while Settings open is not touched.
  Future<bool> openCallSettings(int promptId) {
    final p = _calls.prompt;
    if (state.busy || p is! CallContactsOff || p.id != promptId) {
      return Future.value(false);
    }
    final opened = _calls.openSettings(promptId);
    state = state.copyWith(clearCallPrompt: true);
    return opened;
  }

  /// Handles [message] as a reply to the question [waiting], on the phone, or
  /// returns null when it is a clearly new request (an on-phone command, a
  /// call sentence, or one that starts like a request to the assistant).
  ///
  /// A clear yes answers "Call ...?" and the explanation; a clear no ends any
  /// question. "Who should I call?" takes the name. A choice takes a place or
  /// words of a name or label. Anything else is not a clear answer: the
  /// question is dropped with a plain line, and the words are not sent
  /// anywhere.
  Future<TurnResult>? _replyToCall(
    CallPrompt waiting,
    String message,
    bool voice, [
    Future<void> Function()? beforeLaunch,
  ]) {
    final answer = readCallAnswer(message);
    if (answer == CallAnswer.no) {
      return _callTurn(
        (_) async => _calls.cancel(),
        said: message,
        voice: voice,
      );
    }
    if (answer == CallAnswer.yes) {
      if (waiting is CallConfirm) {
        return _callTurn(
          (_) => _calls.confirm(waiting.id),
          said: message,
          voice: voice,
        );
      }
      if (waiting is CallExplain) {
        return _callTurn(
          (id) => _calls.continueCall(
            waiting.id,
            messageId: id,
            beforeLaunch: beforeLaunch,
          ),
          said: message,
          voice: voice,
        );
      }
      if (waiting is CallPhoneExplain) {
        return _callTurn(
          (_) => _calls.continuePhone(waiting.id, beforeLaunch: beforeLaunch),
          said: message,
          voice: voice,
        );
      }
    } else if (matchLocalCommand(message) != null ||
        readCallPhrase(message) != null ||
        // Waiting on a name, every other reply stays on the phone: a
        // contact name must never reach the server or the model.
        (waiting is! CallWho && looksLikeNewRequest(message))) {
      return null;
    }

    if (waiting is CallWho && answer != CallAnswer.yes) {
      final request =
          readCallPhrase('call $message') ?? CallRequest(name: message);
      return _callTurn(
        (id) => _calls.continueWho(
          waiting.id,
          request,
          messageId: id,
          beforeLaunch: beforeLaunch,
        ),
        said: message,
        voice: voice,
      );
    }
    if (waiting is CallChoose) {
      final at = readCallChoice(message, waiting.options);
      if (at != null) {
        // Chosen in words, so it is still asked.
        return _callTurn(
          (id) => _calls.choose(
            waiting.id,
            at,
            thenConfirm: true,
            messageId: id,
            beforeLaunch: beforeLaunch,
          ),
          said: message,
          voice: voice,
        );
      }
    }
    return _callTurn(
      (_) async => _calls.cancel(unclear: true),
      said: message,
      voice: voice,
    );
  }

  /// Runs one step of a call and shows how it came out. [said] is the
  /// person's own words, added to the thread first. Nothing here sends
  /// anything to the server.
  Future<TurnResult> _callTurn(
    Future<CallOutcome?> Function(int messageId) step, {
    String? said,
    bool voice = false,
  }) async {
    if (said != null) {
      _addMessage(
        ChatMessage(
          id: _nextMessageId++,
          role: ChatRole.user,
          text: said,
          voice: voice,
        ),
      );
    }
    final epoch = _callEpoch;
    final gen = _buildGen;
    final thread = _thread;
    final replyId = _nextMessageId++;
    _callBusy = true;
    state = state.copyWith(busy: true, clearCallPrompt: true);
    CallOutcome? out;
    try {
      out = await step(replyId);
    } on Object {
      // Never the error itself: it could hold a name or a number.
      out = const CallOutcome(CallEnd.stopped, somethingWrongLine);
    }
    // Left, replaced or stopped while it ran: it shows nothing. The dialer
    // may already have opened, though, when only Stop was pressed: that is
    // still noted, and the Undo of the music still goes.
    if (_disposed || epoch != _callEpoch) {
      if (out != null &&
          out.end == CallEnd.opened &&
          !_disposed &&
          gen == _buildGen &&
          thread == _thread) {
        return _showCall(out, replyId);
      }
      return const TurnResult(TurnEnd.canceled);
    }
    _callBusy = false;
    if (out == null) {
      state = state.copyWith(busy: false);
      return const TurnResult.rejected();
    }
    return _showCall(out, replyId);
  }

  /// Puts what a call step came to in the thread. A question stays in
  /// [ChatState.callPrompt], under message [replyId]. Opening the dialer
  /// ends any Undo of the music, which would play it over the call. The same
  /// goes for a call that was placed directly.
  TurnResult _showCall(CallOutcome out, int replyId) {
    final opened = out.end == CallEnd.opened;
    final executor = ref.read(actionExecutorProvider);
    final dropUndo =
        opened &&
        state.undoableId != null &&
        state.undoableId == executor.undoableId;
    if (opened) executor.forgetUndo();
    state = state.copyWith(
      messages: [
        ...state.messages,
        ChatMessage(
          id: replyId,
          role: ChatRole.assistant,
          text: opened ? '' : out.line,
          actions: [
            if (opened)
              ActionNote(
                actionId: 'call-${++_callNotes}',
                label: out.note,
                ok: true,
              ),
          ],
        ),
      ],
      busy: false,
      callPrompt: out.prompt,
      clearCallPrompt: out.prompt == null,
      clearUndoable: dropUndo,
    );
    return TurnResult(switch (out.end) {
      CallEnd.asks => TurnEnd.callAsk,
      CallEnd.opened => TurnEnd.callOpened,
      CallEnd.stopped => TurnEnd.callEnded,
    }, reply: out.line);
  }

  /// Drops the question without a word, for a message that is not an answer.
  void _dropCall() {
    _resetCalls();
    state = state.copyWith(clearCallPrompt: true);
  }

  /// Forgets any question and abandons any call step still running.
  void _resetCalls() {
    _calls.reset();
    _callEpoch++;
  }

  // ---- history ----

  /// The person's earlier chats, newest first. Throws when the server cannot
  /// be asked.
  Future<List<ChatSummary>> listChats() => _backend.chats();

  /// Opens the earlier chat [id] in the thread, to carry on from. Returns
  /// false, with the thread as it was, when it cannot be read.
  ///
  /// The server keeps the words only, so the thread has no cards, and nothing
  /// of the old chat can be undone. A turn that is running is stopped. Offline
  /// and the limit belong to the person, not the chat, and stay.
  Future<bool> openChat(int id) async {
    final StoredChat chat;
    try {
      chat = await _backend.storedChat(id);
    } on Object {
      return false;
    }
    if (_disposed) return false;
    cancel();
    _resetCalls();
    _songQuestion = null;
    _thread++;
    _undoers.clear();
    ref.read(actionExecutorProvider).forgetUndo();
    _lastText = null;
    state = ChatState(
      messages: [
        for (final m in chat.messages)
          // A turn that only played music has no words to show.
          if (m.text.trim().isNotEmpty)
            ChatMessage(id: _nextMessageId++, role: m.role, text: m.text),
      ],
      // A turn that was running ends by itself a moment after the cancel, and
      // clears this then.
      busy: state.busy,
      conversationId: chat.id,
      turns: chat.turns,
      offline: state.offline,
      limit: state.limit,
    );
    return true;
  }

  Future<TurnResult> _refuse(ChatError error) async {
    _addMessage(
      ChatMessage(id: _nextMessageId++, role: ChatRole.assistant, error: error),
    );
    return TurnResult(TurnEnd.failed, error: error);
  }

  Future<TurnResult> _runLocal(
    String message,
    LocalCommand command,
    bool voice,
  ) async {
    _addMessage(
      ChatMessage(
        id: _nextMessageId++,
        role: ChatRole.user,
        text: message,
        voice: voice,
      ),
    );
    final executor = ref.read(actionExecutorProvider);
    final id = 'local-${++_localCommands}';
    final outcome = await executor.run(command.toAction(id));
    // The person asked for this themselves, so the assistant is not told it
    // failed.
    executor.forgetFailure(id);
    if (_disposed) return const TurnResult(TurnEnd.local);
    _addMessage(
      ChatMessage(
        id: _nextMessageId++,
        role: ChatRole.assistant,
        actions: [
          if (outcome != null)
            ActionNote(actionId: id, label: outcome.label, ok: outcome.ok),
        ],
      ),
    );
    state = state.copyWith(
      undoableId: executor.undoableId,
      clearUndoable: executor.undoableId == null,
    );
    return TurnResult(
      TurnEnd.local,
      startedPlayback: outcome?.startedPlayback ?? false,
    );
  }

  /// Asks the server whether [message] is a command it can read, and does it.
  /// Returns null, with the chat free again, when it is not: the server does
  /// not know it, cannot be asked, or is slow. The assistant then answers, and
  /// says what went wrong if it cannot either.
  Future<TurnResult?> _runCommand(
    String message,
    bool voice,
    Future<bool> Function(String line)? onAnnounce,
  ) async {
    state = state.copyWith(busy: true);
    _cancelRequested = false;
    final found = await _resolve(message, voice);
    if (_disposed) return const TurnResult(TurnEnd.canceled);
    if (_cancelRequested) {
      state = state.copyWith(busy: false);
      return const TurnResult(TurnEnd.canceled);
    }
    if (found == null) {
      state = state.copyWith(busy: false);
      return null;
    }
    return _carryOut(found, onAnnounce);
  }

  /// Does what the server's command reader found, and shows what it did. The
  /// chat is already busy.
  Future<TurnResult> _carryOut(
    VoiceResolution found,
    Future<bool> Function(String line)? onAnnounce,
  ) async {
    final executor = ref.read(actionExecutorProvider);
    final id = 'voice-${++_voiceCommands}';
    final replyId = _nextMessageId++;
    _addMessage(
      ChatMessage(id: replyId, role: ChatRole.assistant, finished: false),
    );
    VoiceRun run;
    CardsBlock? started;
    try {
      // Asked before the runner moves the player: it decides on the same
      // answer.
      started = _startedMusic(found, hadQueue: _player.snapshot().hasQueue);
      run = await ref
          .read(voiceCommandRunnerProvider)
          .run(
            found,
            id,
            announce: (line) async {
              _edit(replyId, (m) => m.copyWith(text: line));
              return await onAnnounce?.call(line) ?? true;
            },
            canceled: () => _cancelRequested || _disposed,
          );
    } on Object {
      run = const VoiceRun(
        line: "I couldn't do that.",
        label: "Couldn't do that",
        ok: false,
      );
    }
    if (_disposed) return const TurnResult(TurnEnd.canceled);
    if (run.canceled) {
      _edit(replyId, (m) => m.copyWith(finished: true));
      state = state.copyWith(busy: false);
      return const TurnResult(TurnEnd.canceled);
    }

    // Two or three songs are as near as each other: they are asked about, as
    // choice cards under the question, and the next sentence answers.
    final question = run.question;
    if (question != null) {
      _songQuestion = question;
      _edit(
        replyId,
        (m) => m.copyWith(
          text: run.line,
          finished: true,
          choices: ChoicesBlock(
            question: run.line,
            items: [
              for (final song in question.songs)
                AssistantChoice(card: song, reason: song.artist),
            ],
          ),
        ),
      );
      state = state.copyWith(busy: false);
      return TurnResult(TurnEnd.songAsk, reply: run.line);
    }

    final undo = run.undo;
    if (undo != null) _undoers[id] = undo;
    final label = run.label;
    final card = run.startedPlayback ? started : null;
    _edit(
      replyId,
      (m) => m.copyWith(
        text: run.line,
        finished: true,
        cards: card == null ? null : [card],
        actions: [
          if (label != null) ActionNote(actionId: id, label: label, ok: run.ok),
        ],
      ),
    );
    final undoable = undo != null ? id : executor.undoableId;
    state = state.copyWith(
      busy: false,
      undoableId: undoable,
      clearUndoable: undoable == null,
    );
    return TurnResult(
      TurnEnd.command,
      reply: run.line,
      startedPlayback: run.startedPlayback,
      undoId: undoable == id ? id : null,
    );
  }

  /// The person picked song [index] of [asked]. It is played the way the
  /// sentence asked for it (now, next or at the end), and said as a sure
  /// answer: the person chose it.
  Future<TurnResult> _pickSong(
    SongQuestion asked,
    int index,
    String said,
    bool voice,
    Future<bool> Function(String line)? onAnnounce,
  ) {
    _addMessage(
      ChatMessage(
        id: _nextMessageId++,
        role: ChatRole.user,
        text: said,
        voice: voice,
      ),
    );
    final song = asked.songs[index];
    state = state.copyWith(busy: true);
    _cancelRequested = false;
    return _carryOut(
      VoiceResolution(
        action: switch (asked.mode) {
          PlayMode.next => VoiceAction.playNext,
          PlayMode.append => VoiceAction.addToQueue,
          PlayMode.replace => VoiceAction.playSong,
        },
        confident: true,
        confidence: 100,
        name: song.title,
        subtitle: song.artist,
        mode: asked.mode,
        shuffle: asked.shuffle,
        tracks: [song],
        total: 1,
      ),
      onAnnounce,
    );
  }

  /// "None of these": nothing is played, and the question is over.
  TurnResult _dropSongQuestion(String said, bool voice) {
    const line = 'Okay.';
    _addMessage(
      ChatMessage(
        id: _nextMessageId++,
        role: ChatRole.user,
        text: said,
        voice: voice,
      ),
    );
    _addMessage(
      ChatMessage(
        id: _nextMessageId++,
        role: ChatRole.assistant,
        text: line,
        finished: true,
      ),
    );
    return const TurnResult(TurnEnd.command, reply: line);
  }

  /// Whether "Did you mean A or B?" is waiting for an answer, so that a
  /// sentence said now is the answer to it.
  bool get asksWhichSong => _songQuestion != null;

  /// The songs a command starts, for the Now playing card under its reply, or
  /// null when it starts none.
  ///
  /// The runner replaces the queue when the command says so, and also when
  /// nothing is queued, whatever the command says. Play next and Add to queue
  /// with something already queued only line the songs up behind it, and the
  /// reply shows them as a note.
  CardsBlock? _startedMusic(VoiceResolution found, {required bool hadQueue}) {
    if (!found.action.hasTracks || found.tracks.isEmpty) return null;
    if (found.mode != PlayMode.replace && hadQueue) return null;
    return CardsBlock(
      kind: CardsKind.played,
      items: found.tracks,
      total: max(found.total, found.tracks.length),
    );
  }

  Future<VoiceResolution?> _resolve(String message, bool voice) async {
    try {
      return await _backend
          .resolveVoice(message, voice: voice)
          .timeout(ref.read(assistantTimingsProvider).command);
    } on Object {
      return null;
    }
  }

  Future<TurnResult> _runTurn(
    String message,
    bool voice,
    void Function(String)? onDelta,
    void Function()? onBoundary,
    void Function(String text, String? tool)? onStatus,
  ) async {
    final executor = ref.read(actionExecutorProvider);
    final thread = _thread;
    final replyId = _nextMessageId++;
    _addMessage(
      ChatMessage(
        id: replyId,
        role: ChatRole.assistant,
        steps: const ['Thinking'],
        finished: false,
      ),
    );
    state = state.copyWith(busy: true);
    _cancelRequested = false;

    final failures = executor.takeFailures();
    final request = ChatRequest(
      message: message,
      conversationId: state.conversationId,
      voice: voice,
      nowPlaying: _nowPlaying(),
      failedActions: failures,
    );

    final cap = ref.read(assistantTimingsProvider).firstReply;
    final waited = Stopwatch()..start();
    final opening = _backend.chat(request);
    final ChatCall call;
    try {
      call = await opening.timeout(cap);
    } on TimeoutException {
      // A call that opens after this is dropped.
      unawaited(opening.then((late) => late.cancel(), onError: (_) {}));
      executor.putBack(failures);
      return _end(replyId, error: _slowError());
    } on Object catch (e) {
      // The server never heard it, so it never heard the failures either.
      executor.putBack(failures);
      return _end(replyId, error: _fromException(e));
    }
    _call = call;
    if (_cancelRequested) call.cancel();

    // The reply has to start within the cap. Steps ("Searching your library")
    // do not count: the person has heard nothing yet.
    var slow = false;
    var started = false;
    final left = cap - waited.elapsed;
    final slowTimer = Timer(left.isNegative ? Duration.zero : left, () {
      slow = true;
      call.cancel();
    });
    void replyStarted() {
      started = true;
      slowTimer.cancel();
    }

    var finished = false;
    var startedPlayback = false;
    ChatError? error;
    final reply = StringBuffer();
    try {
      await for (final event in call.events) {
        if (_disposed) break;
        switch (event) {
          case StatusEvent():
            _edit(replyId, (m) => m.copyWith(step: event.text));
            onStatus?.call(event.text, event.tool);
            onBoundary?.call();
          case DeltaEvent():
            replyStarted();
            reply.write(event.text);
            _edit(replyId, (m) => m.copyWith(text: m.text + event.text));
            onDelta?.call(event.text);
          case CardsEvent():
            replyStarted();
            _edit(
              replyId,
              (m) => m.copyWith(
                cards: [
                  ...m.cards,
                  CardsBlock(
                    kind: event.kind,
                    items: event.items,
                    total: event.total,
                  ),
                ],
              ),
            );
            onBoundary?.call();
          case AssistantAction():
            replyStarted();
            final outcome = await executor.run(event);
            if (outcome != null) {
              startedPlayback = startedPlayback || outcome.startedPlayback;
              _edit(
                replyId,
                (m) => m.copyWith(
                  actions: [
                    ...m.actions,
                    ActionNote(
                      actionId: outcome.actionId,
                      label: outcome.label,
                      ok: outcome.ok,
                    ),
                  ],
                ),
              );
              state = state.copyWith(
                undoableId: executor.undoableId,
                clearUndoable: executor.undoableId == null,
              );
            }
            onBoundary?.call();
          case ChoicesEvent():
            replyStarted();
            _edit(
              replyId,
              (m) => m.copyWith(
                choices: ChoicesBlock(
                  question: event.question,
                  items: event.items,
                ),
              ),
            );
            onBoundary?.call();
          case MissingEvent():
            replyStarted();
            _edit(
              replyId,
              (m) => m.copyWith(
                missing: MissingBlock(
                  query: event.query,
                  closest: event.closest,
                ),
              ),
            );
            onBoundary?.call();
          case ConfirmEvent():
            replyStarted();
            _edit(
              replyId,
              (m) => m.copyWith(
                drafts: [
                  ...m.drafts,
                  DraftCard(
                    draftId: event.draftId,
                    name: event.name,
                    description: event.description,
                    tracks: event.tracks,
                    count: event.count,
                  ),
                ],
              ),
            );
            onBoundary?.call();
          case DoneEvent():
            finished = true;
            // The thread may have been replaced while this turn was stopping.
            if (thread == _thread) {
              state = state.copyWith(
                conversationId: event.conversationId > 0
                    ? event.conversationId
                    : null,
                turns: event.turns,
                offline: false,
              );
            }
            onBoundary?.call();
          case ErrorEvent():
            error = _fromEvent(event);
            onBoundary?.call();
        }
      }
    } on Object catch (e) {
      error ??= _fromException(e);
    }
    slowTimer.cancel();
    _call = null;
    if (_disposed) return TurnResult(TurnEnd.canceled, reply: reply.toString());

    if (_cancelRequested) {
      return _end(
        replyId,
        canceled: true,
        reply: reply.toString(),
        played: startedPlayback,
      );
    }
    if (slow && !started && !finished) error = _slowError();
    if (error == null && !finished) {
      error = const ChatError(
        kind: ChatErrorKind.unavailable,
        message: 'The connection dropped before the answer finished.',
        code: 'connection_lost',
        retryable: true,
      );
    }
    return _end(
      replyId,
      error: error,
      reply: reply.toString(),
      played: startedPlayback,
    );
  }

  /// Closes the reply message and the turn.
  TurnResult _end(
    int replyId, {
    ChatError? error,
    bool canceled = false,
    String reply = '',
    bool played = false,
  }) {
    if (_disposed) return TurnResult(TurnEnd.canceled, reply: reply);
    if (error != null) _applyErrorEffects(error);
    _edit(
      replyId,
      (m) => m.copyWith(clearStep: true, finished: true, error: error),
    );
    state = state.copyWith(busy: false);
    return TurnResult(
      canceled
          ? TurnEnd.canceled
          : error != null
          ? TurnEnd.failed
          : TurnEnd.done,
      reply: reply,
      error: error,
      startedPlayback: played,
    );
  }

  // ---- what the server is told ----

  NowPlaying _nowPlaying() {
    final s = _player.snapshot();
    final ids = [for (final t in s.queue.take(100)) t.id];
    return NowPlaying(
      state: s.hasQueue ? (s.playing ? 'playing' : 'paused') : 'stopped',
      trackId: s.current?.id,
      positionSeconds: s.current == null
          ? null
          : s.position.inMilliseconds / 1000,
      queueIds: ids,
      queueLength: s.queue.length,
      repeat: s.repeat.name,
      shuffle: s.shuffle,
      volume: (s.volume * 100).round().clamp(0, 100),
    );
  }

  // ---- errors ----

  ChatError _offlineError() => const ChatError(
    kind: ChatErrorKind.offline,
    message: "You're offline. Pause, Next, Previous and Shuffle still work.",
    code: 'offline',
  );

  ChatError _slowError() => const ChatError(
    kind: ChatErrorKind.unavailable,
    message:
        'The assistant is taking too long. Try again, or ask for a song by name.',
    code: 'assistant_slow',
    retryable: true,
  );

  ChatError _limitError(LimitNotice limit) => ChatError(
    kind: ChatErrorKind.limit,
    message: limit.message,
    code: 'quota_exhausted',
    resetAt: limit.resetAt,
  );

  ChatError _fromEvent(ErrorEvent e) => _classify(
    code: e.code,
    message: e.message,
    retryable: e.retryable,
    retryAfter: e.retryAfter,
    resetAt: e.resetAt,
  );

  ChatError _fromException(Object e) {
    if (e is NetworkException) {
      return const ChatError(
        kind: ChatErrorKind.offline,
        message:
            "Can't reach the server. Pause, Next, Previous and Shuffle still work.",
        code: 'offline',
        retryable: true,
      );
    }
    if (e is ApiTimeoutException) {
      return const ChatError(
        kind: ChatErrorKind.unavailable,
        message: 'The server took too long to answer. Try again.',
        code: 'timeout',
        retryable: true,
      );
    }
    if (e is HttpStatusException) {
      return _classify(
        code: e.code ?? _codeForStatus(e.statusCode),
        message: e.message,
        retryable: e.statusCode >= 500 || e.statusCode == 429,
        retryAfter: e.retryAfter,
      );
    }
    return ChatError(
      kind: ChatErrorKind.generic,
      message: describeError(e),
      retryable: true,
    );
  }

  static String _codeForStatus(int status) => switch (status) {
    404 => 'not_found',
    409 => 'conflict',
    429 => 'rate_limited',
    503 => 'assistant_unavailable',
    _ => status >= 500 ? 'model_error' : 'error',
  };

  ChatError _classify({
    required String code,
    required String message,
    required bool retryable,
    Duration? retryAfter,
    DateTime? resetAt,
  }) {
    final reset = resetAt ?? (retryAfter == null ? null : _now.add(retryAfter));
    switch (code) {
      case 'quota_exhausted':
        return ChatError(
          kind: ChatErrorKind.limit,
          message: message,
          code: code,
          resetAt: reset,
        );
      case 'rate_limited':
        if (retryAfter != null && retryAfter >= _limitWait) {
          return ChatError(
            kind: ChatErrorKind.limit,
            message: message,
            code: code,
            resetAt: reset,
          );
        }
        return ChatError(
          kind: ChatErrorKind.busy,
          message: message,
          code: code,
          retryable: true,
          retryAfter: retryAfter,
        );
      case 'assistant_busy':
        return ChatError(
          kind: ChatErrorKind.busy,
          message: message,
          code: code,
          retryable: true,
          retryAfter: retryAfter,
        );
      case 'not_found':
      case 'conflict':
        // The conversation is gone or full: the next try starts a new one.
        return ChatError(
          kind: ChatErrorKind.generic,
          message: message,
          code: code,
          retryable: true,
        );
      case 'assistant_unavailable':
      case 'model_unavailable':
      case 'model_timeout':
      case 'model_error':
      case 'empty_reply':
      case 'too_many_steps':
      case 'internal':
        return ChatError(
          kind: ChatErrorKind.unavailable,
          message: message,
          code: code,
          retryable: retryable,
          retryAfter: retryAfter,
        );
    }
    return ChatError(
      kind: ChatErrorKind.generic,
      message: message,
      code: code,
      retryable: retryable,
      retryAfter: retryAfter,
    );
  }

  /// What an error changes besides its message.
  void _applyErrorEffects(ChatError error) {
    switch (error.kind) {
      case ChatErrorKind.offline:
        state = state.copyWith(offline: true);
      case ChatErrorKind.limit:
        state = state.copyWith(
          limit: LimitNotice(message: error.message, resetAt: error.resetAt),
        );
      default:
        break;
    }
    if (error.code == 'not_found' || error.code == 'conflict') {
      state = state.copyWith(clearConversation: true, turns: 0);
    }
  }

  /// Asks the server whether it can be reached and whether the day's limit is
  /// still used up. Clears Offline when it answers.
  Future<void> recheck() async {
    try {
      final status = await _backend.status();
      if (_disposed) return;
      state = status.quotaExhausted
          ? state.copyWith(
              offline: false,
              limit: LimitNotice(
                message: "Today's free limit is used up.",
                resetAt: status.resetAt,
              ),
            )
          : state.copyWith(offline: false, clearLimit: true);
    } on NetworkException {
      if (!_disposed) state = state.copyWith(offline: true);
    } on Object {
      // The server answered with something other than the status: it is
      // reachable, and the screen shows its own message elsewhere.
      if (!_disposed) state = state.copyWith(offline: false);
    }
  }

  // ---- actions and cards ----

  /// Undoes action [actionId], when it is still the latest.
  Future<void> undo(String actionId) async {
    final executor = ref.read(actionExecutorProvider);
    final takeBack = _undoers.remove(actionId);
    final ok = takeBack != null
        ? await takeBack()
        : await executor.undo(actionId);
    // A change that could not be taken back can be tried again.
    if (!ok && takeBack != null) _undoers[actionId] = takeBack;
    if (_disposed) return;
    // A playlist change that could not be taken back keeps its Undo. After
    // any other Undo, what is left to undo is the executor's own.
    final String? next = takeBack != null
        ? (ok ? null : actionId)
        : executor.undoableId;
    state = state.copyWith(
      messages: [
        for (final m in state.messages)
          m.copyWith(
            actions: [
              for (final a in m.actions)
                ok && a.actionId == actionId ? a.copyWith(undone: true) : a,
            ],
          ),
      ],
      undoableId: next,
      clearUndoable: next == null,
    );
  }

  /// Plays [cards] from the one at [index] on. Returns whether it started.
  Future<bool> playCards(List<AssistantCard> cards, int index) async {
    // A tap on a card is an answer to "Did you mean A or B?" too.
    _songQuestion = null;
    final tracks = [for (final c in cards.skip(index)) c.toTrack()];
    if (tracks.isEmpty) return false;
    try {
      await _player.playNow(tracks);
      return true;
    } on Object {
      return false;
    }
  }

  // ---- playlist drafts ----

  /// Saves the draft: makes the playlist, then adds every track. A failure part
  /// way is shown on the card, and saving again finishes the job without
  /// making a second playlist.
  Future<void> saveDraft(int messageId, String draftId) async {
    final draft = _draft(messageId, draftId);
    if (draft == null ||
        draft.status == DraftStatus.saving ||
        draft.status == DraftStatus.saved ||
        draft.status == DraftStatus.discarded) {
      return;
    }
    _editDraft(
      messageId,
      draftId,
      (d) => d.copyWith(status: DraftStatus.saving, clearError: true),
    );
    final repo = ref.read(playlistRepositoryProvider);
    try {
      var playlistId = draft.playlistId;
      if (playlistId == null) {
        playlistId = await repo.create(draft.name);
        if (playlistId == null) throw const BadResponseException();
        final made = playlistId;
        _editDraft(messageId, draftId, (d) => d.copyWith(playlistId: made));
      }
      for (var i = draft.added; i < draft.tracks.length; i++) {
        await repo.addTrack(playlistId, draft.tracks[i].id);
        _editDraft(messageId, draftId, (d) => d.copyWith(added: i + 1));
      }
      _editDraft(
        messageId,
        draftId,
        (d) => d.copyWith(status: DraftStatus.saved),
      );
      if (!_disposed) ref.invalidate(playlistsProvider);
    } on Object catch (e) {
      _editDraft(
        messageId,
        draftId,
        (d) => d.copyWith(status: DraftStatus.failed, error: describeError(e)),
      );
    }
  }

  /// Turns the draft down. Nothing was saved, and nothing will be.
  void discardDraft(int messageId, String draftId) {
    final draft = _draft(messageId, draftId);
    if (draft == null || draft.status == DraftStatus.saving) return;
    if (draft.status == DraftStatus.saved) return;
    _editDraft(
      messageId,
      draftId,
      (d) => d.copyWith(status: DraftStatus.discarded),
    );
  }

  DraftCard? _draft(int messageId, String draftId) {
    for (final m in state.messages) {
      if (m.id != messageId) continue;
      for (final d in m.drafts) {
        if (d.draftId == draftId) return d;
      }
    }
    return null;
  }

  void _editDraft(
    int messageId,
    String draftId,
    DraftCard Function(DraftCard) change,
  ) {
    if (_disposed) return;
    _edit(
      messageId,
      (m) => m.copyWith(
        drafts: [
          for (final d in m.drafts) d.draftId == draftId ? change(d) : d,
        ],
      ),
    );
  }

  // ---- the thread ----

  void _addMessage(ChatMessage message) {
    if (_disposed) return;
    state = state.copyWith(messages: [...state.messages, message]);
  }

  void _edit(int id, ChatMessage Function(ChatMessage) change) {
    if (_disposed) return;
    state = state.copyWith(
      messages: [for (final m in state.messages) m.id == id ? change(m) : m],
    );
  }
}
