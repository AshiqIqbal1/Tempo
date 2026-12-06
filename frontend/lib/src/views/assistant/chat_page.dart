import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/ask_request.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/dictation.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_cards.dart';
import 'package:tempo/src/views/assistant/voice_page.dart';

const _examples = [
  'Play something upbeat',
  'Make a playlist for a rainy Sunday',
  'Play some jazz',
];

/// "Back at 5:00 PM", "Back tomorrow at 1:00 AM": when a used up limit ends,
/// in the phone's own time.
String resetLabel(BuildContext context, DateTime now, DateTime resetAt) {
  final back = resetAt.toLocal();
  final today = now.toLocal();
  final time = MaterialLocalizations.of(
    context,
  ).formatTimeOfDay(TimeOfDay.fromDateTime(back));
  final sameDay =
      back.year == today.year &&
      back.month == today.month &&
      back.day == today.day;
  if (sameDay) return 'Back at $time.';
  final tomorrow = DateTime(today.year, today.month, today.day + 1);
  final isTomorrow =
      back.year == tomorrow.year &&
      back.month == tomorrow.month &&
      back.day == tomorrow.day;
  if (isTomorrow) return 'Back tomorrow at $time.';
  return 'Back on ${MaterialLocalizations.of(context).formatShortDate(back)} '
      'at $time.';
}

/// The assistant chat: a thread of messages with cards under them, and a box
/// to type, speak (microphone) or open voice mode.
class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key, required this.onUseSearch});

  /// Goes to Search, for a day on which the assistant has no messages left.
  final VoidCallback onUseSearch;

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  Timer? _limitTimer;
  DateTime? _limitTimerFor;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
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

  /// Draws the screen again when a used up limit ends, so the banner goes and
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

  @override
  void dispose() {
    _limitTimer?.cancel();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  ChatController get _chat => ref.read(chatControllerProvider.notifier);

  Future<void> _submit([String? given]) async {
    final text = (given ?? _text.text).trim();
    if (text.isEmpty) return;
    _text.clear();
    ref.read(dictationControllerProvider.notifier).clear();
    await _chat.send(text);
  }

  Future<void> _play(List<dynamic> cards, int index) async {
    final played = await _chat.playCards(List.of(cards.cast()), index);
    if (!played && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text("Couldn't play that")));
    }
  }

  void _openVoice() {
    Navigator.of(context, rootNavigator: true).push(voicePageRoute(context));
  }

  @override
  Widget build(BuildContext context) {
    final chat = ref.watch(chatControllerProvider);
    final dictation = ref.watch(dictationControllerProvider);
    final now = ref.watch(assistantNowProvider)();
    ref.listen<DictationState>(dictationControllerProvider, (prev, next) {
      if (next.text.isNotEmpty && next.text != prev?.text) {
        _text.value = TextEditingValue(
          text: next.text,
          selection: TextSelection.collapsed(offset: next.text.length),
        );
      }
    });
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final gutter = TempoTokens.size.gutter;
    _watchLimit(chat.limit, now);
    final limit = chat.limit != null && !chat.limit!.expiredAt(now)
        ? chat.limit
        : null;
    final blocked = chat.offline || limit != null;
    final maxChars =
        ref.watch(assistantAvailabilityProvider).status?.messageChars ?? 2000;
    final canSend = _text.text.trim().isNotEmpty;
    final lastIndex = chat.messages.length - 1;

    return Scaffold(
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
                Padding(
                  padding: EdgeInsets.fromLTRB(gutter, sp.sm, sp.xs, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            'Assistant',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.titleLarge.copyWith(color: c.text),
                          ),
                        ),
                      ),
                      if (chat.messages.isNotEmpty)
                        IconButton(
                          key: const Key('assistant-new-chat'),
                          tooltip: 'New chat',
                          onPressed: () {
                            _chat.newChat();
                            ref
                                .read(dictationControllerProvider.notifier)
                                .clear();
                          },
                          icon: const Icon(Icons.add_comment_outlined),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: chat.messages.isEmpty
                      ? _EmptyChat(
                          blocked: blocked,
                          onExample: (text) => unawaited(_submit(text)),
                        )
                      : ListView.builder(
                          reverse: true,
                          padding: EdgeInsets.fromLTRB(
                            gutter,
                            sp.sm,
                            gutter,
                            sp.sm,
                          ),
                          itemCount: chat.messages.length,
                          itemBuilder: (context, i) {
                            final index = lastIndex - i;
                            final message = chat.messages[index];
                            return _MessageView(
                              key: ValueKey(message.id),
                              message: message,
                              isLast: index == lastIndex,
                              busy: chat.busy,
                              undoableId: chat.undoableId,
                              onPlay: (cards, at) =>
                                  unawaited(_play(cards, at)),
                              onUndo: (id) => unawaited(_chat.undo(id)),
                              onSave: (draftId) => unawaited(
                                _chat.saveDraft(message.id, draftId),
                              ),
                              onDiscard: (draftId) =>
                                  _chat.discardDraft(message.id, draftId),
                              onRetry: () => unawaited(_chat.retry()),
                            );
                          },
                        ),
                ),
                if (chat.offline)
                  _Banner(
                    key: const Key('assistant-offline-banner'),
                    icon: Icons.cloud_off_rounded,
                    lines: const [
                      "You're offline. Pause, Next, Previous and Shuffle "
                          'still work.',
                    ],
                  ),
                if (limit != null)
                  _Banner(
                    key: const Key('assistant-limit-banner'),
                    icon: Icons.hourglass_bottom_rounded,
                    lines: [
                      limit.message,
                      if (limit.resetAt != null)
                        resetLabel(context, now, limit.resetAt!),
                    ],
                    action: TextButton(
                      key: const Key('assistant-use-search'),
                      onPressed: widget.onUseSearch,
                      child: const Text('Use search'),
                    ),
                  ),
                if (chat.suggestNewChat)
                  _Banner(
                    key: const Key('assistant-new-chat-hint'),
                    icon: Icons.add_comment_outlined,
                    lines: const [
                      'This chat is getting long. Start a new one for better '
                          'answers.',
                    ],
                    onTap: _chat.newChat,
                  ),
                if (dictation.notice != null)
                  _Notice(
                    text: dictation.notice!,
                    action: dictation.canOpenSettings
                        ? TextButton(
                            key: const Key('assistant-mic-settings'),
                            onPressed: () => unawaited(
                              ref
                                  .read(dictationControllerProvider.notifier)
                                  .openSettings(),
                            ),
                            child: const Text('Open settings'),
                          )
                        : null,
                  ),
                Padding(
                  padding: EdgeInsets.fromLTRB(gutter, sp.xs, gutter, sp.sm),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          key: const Key('assistant-input'),
                          controller: _text,
                          focusNode: _focus,
                          minLines: 1,
                          maxLines: 5,
                          maxLength: maxChars,
                          maxLengthEnforcement: MaxLengthEnforcement.enforced,
                          keyboardType: TextInputType.multiline,
                          textInputAction: TextInputAction.send,
                          textCapitalization: TextCapitalization.sentences,
                          onSubmitted: (_) => unawaited(_submit()),
                          style: t.body.copyWith(color: c.text),
                          decoration: InputDecoration(
                            counterText: '',
                            hintText: blocked
                                ? 'Pause, Next, Previous or Shuffle'
                                : 'Ask for music',
                            border: OutlineInputBorder(
                              borderRadius: TempoTokens.radius.pillAll,
                              borderSide: BorderSide.none,
                            ),
                            suffixIcon: IconButton(
                              key: const Key('assistant-mic'),
                              tooltip: dictation.listening
                                  ? 'Stop listening'
                                  : 'Speak',
                              onPressed: () => unawaited(
                                ref
                                    .read(dictationControllerProvider.notifier)
                                    .toggle(),
                              ),
                              icon: Icon(
                                dictation.listening
                                    ? Icons.mic_rounded
                                    : Icons.mic_none_rounded,
                                color: dictation.listening
                                    ? context.accent.color
                                    : c.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: sp.xxs),
                      IconButton(
                        key: const Key('assistant-voice'),
                        tooltip: 'Voice mode',
                        onPressed: _openVoice,
                        icon: const Icon(Icons.graphic_eq_rounded),
                      ),
                      if (chat.busy)
                        IconButton.filled(
                          key: const Key('assistant-stop'),
                          tooltip: 'Stop',
                          onPressed: _chat.cancel,
                          icon: const Icon(Icons.stop_rounded),
                        )
                      else
                        IconButton.filled(
                          key: const Key('assistant-send'),
                          tooltip: 'Send',
                          onPressed: canSend
                              ? () => unawaited(_submit())
                              : null,
                          icon: const Icon(Icons.arrow_upward_rounded),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat({required this.blocked, required this.onExample});

  final bool blocked;
  final void Function(String text) onExample;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(
            child: Padding(
              padding: EdgeInsets.all(sp.lg),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.auto_awesome_rounded,
                    size: TempoTokens.size.iconLarge,
                    color: context.accent.color,
                  ),
                  SizedBox(height: sp.sm),
                  Text(
                    'What do you want to hear?',
                    textAlign: TextAlign.center,
                    style: t.titleMedium.copyWith(color: c.text),
                  ),
                  SizedBox(height: sp.xxs),
                  Text(
                    'Ask in your own words, by typing or talking.',
                    textAlign: TextAlign.center,
                    style: t.bodySmall.copyWith(color: c.textSecondary),
                  ),
                  if (!blocked) ...[
                    SizedBox(height: sp.md),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: sp.xs,
                      runSpacing: sp.xs,
                      children: [
                        for (var i = 0; i < _examples.length; i++)
                          ActionChip(
                            key: Key('assistant-example-$i'),
                            label: Text(_examples[i]),
                            onPressed: () => onExample(_examples[i]),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    super.key,
    required this.icon,
    required this.lines,
    this.action,
    this.onTap,
  });

  final IconData icon;
  final List<String> lines;
  final Widget? action;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final body = Padding(
      padding: EdgeInsets.symmetric(horizontal: sp.sm, vertical: sp.xs),
      child: Row(
        children: [
          Icon(icon, color: c.warn, size: TempoTokens.size.icon),
          SizedBox(width: sp.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final line in lines)
                  Text(
                    line,
                    style: t.bodySmall.copyWith(color: c.textSecondary),
                  ),
              ],
            ),
          ),
          ?action,
        ],
      ),
    );
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: TempoTokens.size.gutter,
        vertical: sp.xxs,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surface2,
          borderRadius: TempoTokens.radius.cardAll,
        ),
        child: onTap == null
            ? body
            : InkWell(
                borderRadius: TempoTokens.radius.cardAll,
                onTap: onTap,
                child: body,
              ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text, this.action});

  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: TempoTokens.size.gutter),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: t.bodySmall.copyWith(color: c.textSecondary),
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}

class _MessageView extends StatelessWidget {
  const _MessageView({
    super.key,
    required this.message,
    required this.isLast,
    required this.busy,
    required this.undoableId,
    required this.onPlay,
    required this.onUndo,
    required this.onSave,
    required this.onDiscard,
    required this.onRetry,
  });

  final ChatMessage message;
  final bool isLast;
  final bool busy;
  final String? undoableId;
  final PlayCards onPlay;
  final void Function(String actionId) onUndo;
  final void Function(String draftId) onSave;
  final void Function(String draftId) onDiscard;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final mine = message.role == ChatRole.user;
    final accent = context.accent.color;
    final step = message.step;
    final error = message.error;
    final working = !mine && !message.finished;

    final bubble = message.text.isEmpty
        ? null
        : DecoratedBox(
            decoration: BoxDecoration(
              color: mine ? accent.withValues(alpha: 0.24) : c.surface2,
              borderRadius: TempoTokens.radius.cardAll,
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: sp.md, vertical: sp.sm),
              child: Text(message.text, style: t.body.copyWith(color: c.text)),
            ),
          );

    return Padding(
      padding: EdgeInsets.only(bottom: sp.sm),
      child: Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: mine
                ? MediaQuery.sizeOf(context).width * 0.8
                : double.infinity,
          ),
          child: Column(
            crossAxisAlignment: mine
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.stretch,
            children: [
              if (bubble != null)
                Align(
                  alignment: mine
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  child: bubble,
                ),
              if (working && (step != null || message.text.isEmpty))
                Padding(
                  padding: EdgeInsets.only(top: sp.xxs, left: sp.xs),
                  child: Row(
                    key: const Key('assistant-step'),
                    children: [
                      SizedBox.square(
                        dimension: TempoTokens.size.iconSmall,
                        child: CircularProgressIndicator(
                          strokeWidth: TempoTokens.size.spinnerStroke,
                        ),
                      ),
                      SizedBox(width: sp.xs),
                      Flexible(
                        child: Text(
                          step ?? 'Thinking',
                          style: t.bodySmall.copyWith(color: c.textSecondary),
                        ),
                      ),
                    ],
                  ),
                ),
              for (final block in message.cards)
                CardsBlockView(block: block, onPlay: onPlay),
              for (final draft in message.drafts)
                DraftCardTile(
                  draft: draft,
                  onSave: () => onSave(draft.draftId),
                  onDiscard: () => onDiscard(draft.draftId),
                  onPlay: () => onPlay(draft.tracks, 0),
                ),
              ActionNotesView(
                notes: message.actions,
                undoableId: undoableId,
                onUndo: onUndo,
              ),
              if (error != null)
                Padding(
                  padding: EdgeInsets.only(top: sp.xs),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: c.danger.withValues(alpha: 0.12),
                      borderRadius: TempoTokens.radius.cardAll,
                    ),
                    child: Padding(
                      padding: EdgeInsets.all(sp.sm),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            error.message,
                            style: t.bodySmall.copyWith(color: c.text),
                          ),
                          if (error.retryable && isLast && !busy)
                            TextButton(
                              key: const Key('assistant-retry'),
                              onPressed: onRetry,
                              child: const Text('Try again'),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
