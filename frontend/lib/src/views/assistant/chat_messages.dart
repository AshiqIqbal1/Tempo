import 'package:flutter/material.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_cards.dart';
import 'package:tempo/src/views/assistant/chat_choice_cards.dart';

/// The small buttons that run a local command (Pause, Next, Previous,
/// Shuffle) with no assistant, such as under a used up limit or offline.
/// [onCommand] is given the words to send ("Pause").
class CommandChips extends StatelessWidget {
  const CommandChips({
    super.key,
    required this.onCommand,
    this.commands = const ['Pause', 'Next'],
  });

  final void Function(String text) onCommand;
  final List<String> commands;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    return Wrap(
      spacing: sp.xs,
      runSpacing: sp.xxs,
      children: [
        for (final text in commands)
          ActionChip(label: Text(text), onPressed: () => onCommand(text)),
      ],
    );
  }
}

/// One message of the thread: the words, and under a reply the parts in their
/// fixed order: words, songs, music started with Undo, asking back, a draft,
/// then what went wrong.
class ChatMessageView extends StatelessWidget {
  const ChatMessageView({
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
    required this.onNone,
    required this.onSearchAll,
    required this.onSongsLike,
    required this.onUseSearch,
    required this.onCommand,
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

  /// "None of these", under a question to pick one.
  final VoidCallback onNone;

  /// Search all songs for what was not found.
  final void Function(String query) onSearchAll;

  /// Ask for songs like what was not found.
  final void Function(String query) onSongsLike;
  final VoidCallback onUseSearch;

  /// Runs a local command by its words ("Pause").
  final void Function(String text) onCommand;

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
                if (block.kind == CardsKind.played)
                  NowPlayingCard(
                    block: block,
                    notes: message.actions,
                    undoableId: undoableId,
                    onUndo: onUndo,
                    onPlay: onPlay,
                  )
                else
                  CardsBlockView(block: block, onPlay: onPlay),
              if (message.choices case final choices?)
                ChoicesBlockView(
                  block: choices,
                  onPlay: onPlay,
                  onNone: onNone,
                ),
              if (message.missing case final missing?)
                MissingBlockView(
                  block: missing,
                  onPlay: onPlay,
                  onSearchAll: onSearchAll,
                  onSongsLike: onSongsLike,
                ),
              for (final draft in message.drafts)
                DraftCardTile(
                  draft: draft,
                  onSave: () => onSave(draft.draftId),
                  onDiscard: () => onDiscard(draft.draftId),
                  onPlay: () => onPlay(draft.tracks, 0),
                ),
              // The notes of a reply that started music sit inside its Now
              // playing card; any other reply shows them as chips.
              if (!message.cards.any((b) => b.kind == CardsKind.played))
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
