import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/ask_request.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/dictation.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/assistant_orb.dart';
import 'package:tempo/src/views/assistant/chat_call_cards.dart';
import 'package:tempo/src/views/assistant/chat_composer.dart';
import 'package:tempo/src/views/assistant/chat_empty.dart';
import 'package:tempo/src/views/assistant/chat_header.dart';
import 'package:tempo/src/views/assistant/chat_history.dart';
import 'package:tempo/src/views/assistant/chat_messages.dart';
import 'package:tempo/src/views/assistant/chat_notices.dart';
import 'package:tempo/src/views/assistant/voice_page.dart';
import 'package:tempo/src/views/search.dart';
import 'package:tempo/src/widgets/wash.dart';

export 'package:tempo/src/views/assistant/reset_label.dart';

/// The assistant chat: a thread of messages with cards under them, and a box
/// to type, speak (microphone) or open voice mode.
class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key, required this.onUseSearch});

  /// Goes to Search, for a day on which the assistant has no messages left.
  final VoidCallback onUseSearch;

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage>
    with WidgetsBindingObserver {
  final _text = TextEditingController();
  final _focus = FocusNode();
  Timer? _limitTimer;
  DateTime? _limitTimerFor;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Ask the server how the day stands, so a used up limit shows now and not
    // only after a message has failed.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_chat.recheck());
    });
    ref.listenManual<String?>(assistantAskProvider, (_, prompt) {
      if (prompt != null) _takeAsk();
    }, fireImmediately: true);
  }

  /// Puts a question another screen left (the Queue sheet) in the box, ready
  /// to send. It waits for the frame because a provider may not change while
  /// the tree builds, and the box is only there once the page is built.
  void _takeAsk() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        final prompt = ref.read(assistantAskProvider);
        if (!mounted || prompt == null) return;
        _text.value = TextEditingValue(
          text: prompt,
          selection: TextSelection.collapsed(offset: prompt.length),
        );
        _focus.requestFocus();
        ref.read(assistantAskProvider.notifier).clear();
      })
      ..ensureVisualUpdate();
  }

  /// Draws the screen again when a used up limit ends, so the panel goes and
  /// the box works without the person having to do anything.
  void _watchLimit(LimitNotice? limit, DateTime now) {
    final end = limit?.resetAt;
    if (end == _limitTimerFor) return;
    _limitTimer?.cancel();
    _limitTimerFor = end;
    if (end == null) return;
    final wait = end.difference(now);
    _limitTimer = Timer(wait.isNegative ? Duration.zero : wait, () {
      if (mounted) setState(() {});
    });
  }

  /// A question about a call does not wait while the phone is locked or
  /// another app is open: nothing dials on the way back.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden) {
      return;
    }
    if (ref.read(chatControllerProvider).callPrompt != null) {
      _chat.cancelCall();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _limitTimer?.cancel();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  ChatController get _chat => ref.read(chatControllerProvider.notifier);
  Dictation get _dictation => ref.read(dictationControllerProvider.notifier);

  Future<void> _submit([String? given]) async {
    final text = (given ?? _text.text).trim();
    if (text.isEmpty) return;
    // A reply is on its way: keep what was typed for after it.
    if (ref.read(chatControllerProvider).busy) return;
    _text.clear();
    _dictation.clear();
    await _chat.send(text);
  }

  late final CallActions _callActions = CallActions(
    onConfirm: (id) => unawaited(_chat.confirmCall(id)),
    onContinue: (id) => unawaited(_chat.continueCall(id)),
    onChoose: (id, index) => unawaited(_chat.chooseCall(id, index)),
    onCancel: _chat.cancelCall,
    onOpenSettings: (id) => unawaited(_chat.openCallSettings(id)),
  );

  /// "Call " in the box, ready for a name. It sends nothing.
  void _composeCall() {
    const start = 'Call ';
    _text.value = const TextEditingValue(
      text: start,
      selection: TextSelection.collapsed(offset: start.length),
    );
    _focus.requestFocus();
  }

  Future<void> _play(List<dynamic> cards, int index) async {
    final played = await _chat.playCards(List.of(cards.cast()), index);
    if (!played && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text("Couldn't play that")));
    }
  }

  // Never watch the voice controller here: it ends when voice mode closes, and
  // a watch from this page would keep it alive.
  void _openVoice() {
    Navigator.of(context, rootNavigator: true).push(voicePageRoute(context));
  }

  void _openSearch(String query) {
    Navigator.of(
      context,
      rootNavigator: true,
    ).push(MaterialPageRoute<void>(builder: (_) => _SearchRoute(query: query)));
  }

  void _newChat() {
    _chat.newChat();
    _dictation.clear();
  }

  /// The words the recognizer ends with go into the box, to read, fix and send.
  void _takeDictation(DictationState? prev, DictationState next) {
    if (next.listening || next.text.isEmpty) return;
    final stopped = prev?.listening ?? false;
    if (!stopped && next.text == prev?.text) return;
    _text.value = TextEditingValue(
      text: next.text,
      selection: TextSelection.collapsed(offset: next.text.length),
    );
    // The words live in the box now. Dropping them from the recognizer keeps
    // them from coming back over what the person edits, if the mic is used
    // again and hears nothing.
    scheduleMicrotask(() {
      if (mounted) _dictation.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final chat = ref.watch(chatControllerProvider);
    final dictation = ref.watch(dictationControllerProvider);
    final now = ref.watch(assistantNowProvider)();
    final status = ref.watch(assistantAvailabilityProvider).status;
    ref.listen<DictationState>(dictationControllerProvider, _takeDictation);
    ref.listen<AsyncValue<bool>>(deviceOfflineProvider, (prev, next) {
      // The controller clears its own offline flag, so this is the moment to
      // ask the server again whether the day's answers are used up.
      if (prev?.valueOrNull == true && next.valueOrNull == false) {
        unawaited(_chat.recheck());
      }
    });
    const sp = TempoTokens.space;
    final gutter = TempoTokens.size.gutter;
    _watchLimit(chat.limit, now);
    final limit = chat.limit != null && !chat.limit!.expiredAt(now)
        ? chat.limit
        : null;
    final blocked = chat.offline || limit != null;
    final block = chat.offline
        ? ComposerBlock.offline
        : limit != null
        ? ComposerBlock.limit
        : ComposerBlock.none;
    final blockedHint = chat.offline
        ? 'Ask again when you are back online'
        : askAgainLabel(context, now, limit?.resetAt);
    final lastIndex = chat.messages.length - 1;
    final orbMood = dictation.listening
        ? AssistantOrbMood.listening
        : chat.busy
        ? AssistantOrbMood.thinking
        : AssistantOrbMood.idle;
    // The limit is said once. If the thread already has its card, nothing
    // else repeats it.
    final limitToldInThread = chat.messages.any(
      (m) => m.error?.kind == ChatErrorKind.limit,
    );

    return AccentWash.header(
      height: TempoTokens.size.washHeight,
      strength: TempoTokens.wash.soft,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: TempoTokens.size.maxContentWidth,
              ),
              child: Column(
                children: [
                  ChatHeader(
                    orbMood: orbMood,
                    level: dictation.level,
                    showNewChat: chat.messages.isNotEmpty,
                    onVoice: _openVoice,
                    onHistory: () => unawaited(showChatHistory(context)),
                    onNewChat: _newChat,
                  ),
                  Expanded(
                    child: chat.messages.isEmpty
                        ? EmptyChat(
                            provider: status?.provider,
                            blocked: blocked,
                            micNotice: dictation.notice != null,
                            liveWords: dictation.listening
                                ? dictation.text
                                : null,
                            onAsk: (text) => unawaited(_submit(text)),
                            onCompose: _composeCall,
                          )
                        : ListView.builder(
                            reverse: true,
                            padding: EdgeInsets.fromLTRB(
                              gutter,
                              sp.sm,
                              gutter,
                              sp.sm,
                            ),
                            // The words being said sit under the last
                            // message, which is the start of a reversed list.
                            itemCount:
                                chat.messages.length +
                                (dictation.listening ? 1 : 0),
                            itemBuilder: (context, i) {
                              if (dictation.listening) {
                                if (i == 0) {
                                  return Padding(
                                    padding: EdgeInsets.only(bottom: sp.sm),
                                    child: LiveWordsBubble(
                                      text: dictation.text,
                                      listening: true,
                                    ),
                                  );
                                }
                                i--;
                              }
                              final index = lastIndex - i;
                              final message = chat.messages[index];
                              return ChatMessageView(
                                key: ValueKey(message.id),
                                message: message,
                                isLast: index == lastIndex,
                                busy: chat.busy,
                                onPlay: (cards, at) =>
                                    unawaited(_play(cards, at)),
                                onSave: (draftId) => unawaited(
                                  _chat.saveDraft(message.id, draftId),
                                ),
                                onDiscard: (draftId) =>
                                    _chat.discardDraft(message.id, draftId),
                                onRetry: () => unawaited(_chat.retry()),
                                onNone: () =>
                                    unawaited(_submit('None of these')),
                                onSearchAll: _openSearch,
                                onSongsLike: (query) =>
                                    unawaited(_submit('Songs like $query')),
                                onUseSearch: widget.onUseSearch,
                                onCommand: (text) =>
                                    unawaited(_chat.send(text)),
                                callPrompt:
                                    chat.callPrompt?.messageId == message.id
                                    ? chat.callPrompt
                                    : null,
                                callActions: _callActions,
                              );
                            },
                          ),
                  ),
                  ChatNotices(
                    offline: chat.offline,
                    limit: limit,
                    limitToldInThread: limitToldInThread,
                    suggestNewChat: chat.suggestNewChat,
                    micNotice: dictation.notice,
                    canOpenSettings: dictation.canOpenSettings,
                    onCommand: (text) => unawaited(_chat.send(text)),
                    onUseSearch: widget.onUseSearch,
                    onNewChat: _newChat,
                    onOpenSettings: () => unawaited(_dictation.openSettings()),
                  ),
                  if (dictation.listening)
                    ListeningStrip(
                      level: dictation.level,
                      onCancel: _dictation.clear,
                      onDone: () => unawaited(_dictation.toggle()),
                    )
                  else
                    ChatComposer(
                      controller: _text,
                      focusNode: _focus,
                      maxChars: status?.messageChars ?? 2000,
                      busy: chat.busy,
                      block: block,
                      blockedHint: blockedHint,
                      onSubmit: () => unawaited(_submit()),
                      onStop: _chat.cancel,
                      onMic: () => unawaited(_dictation.toggle()),
                      onVoice: _openVoice,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Search on a page of its own over the shell, with a way back, for the
/// words the assistant could not find.
class _SearchRoute extends StatelessWidget {
  const _SearchRoute({required this.query});

  final String query;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(leading: const BackButton()),
      body: SearchView(initialQuery: query),
    );
  }
}
