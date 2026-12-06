import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/assistant_orb.dart';
import 'package:tempo/src/views/assistant/chat_cards.dart';
import 'package:tempo/src/views/assistant/chat_choice_cards.dart';
import 'package:tempo/src/views/assistant/reset_label.dart';

/// [style] in the given weight. The fonts are variable, so the `wght` axis is
/// named as well as the weight, as the type tokens do.
TextStyle _weight(TextStyle style, int weight) => style.copyWith(
  fontWeight: FontWeight.values[(weight ~/ 100) - 1],
  fontVariations: [FontVariation('wght', weight.toDouble())],
);

/// Your message and the words you are saying: the accent at 22% over the
/// surface, with the sharp corner at the bottom right where it points to you.
Widget _softBubble(BuildContext context, {required Key key, Widget? child}) {
  const sp = TempoTokens.space;
  return DecoratedBox(
    key: key,
    decoration: BoxDecoration(
      color: Color.alphaBlend(
        context.accent.color.withValues(alpha: 0.22),
        context.colors.surface1,
      ),
      borderRadius: const BorderRadius.only(
        topLeft: Radius.circular(22),
        topRight: Radius.circular(22),
        bottomLeft: Radius.circular(22),
        bottomRight: Radius.circular(6),
      ),
    ),
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: sp.md, vertical: 11),
      child: child,
    ),
  );
}

/// The icon each local command wears on its chip.
const _commandIcons = <String, IconData>{
  'Pause': Icons.pause_rounded,
  'Next': Icons.skip_next_rounded,
  'Previous': Icons.skip_previous_rounded,
  'Shuffle': Icons.shuffle_rounded,
};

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
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final text in commands)
          _CommandChip(text: text, onTap: () => onCommand(text)),
      ],
    );
  }
}

/// A pill 36 high that sits in a 44 high tap area, so it is easy to hit.
class _CommandChip extends StatelessWidget {
  const _CommandChip({required this.text, required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    final icon = _commandIcons[text];
    return Semantics(
      button: true,
      label: text,
      excludeSemantics: true,
      onTap: onTap,
      child: GestureDetector(
        key: Key('command-chip-$text'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          height: TempoTokens.size.minTouch - 4,
          child: Center(
            widthFactor: 1,
            child: ConstrainedBox(
              key: Key('command-chip-pill-$text'),
              constraints: BoxConstraints(
                minHeight: TempoTokens.size.chipHeight,
              ),
              child: Material(
                color: c.surface2,
                shape: const StadiumBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (icon != null) ...[
                            Icon(
                              icon,
                              size: TempoTokens.size.iconSmall,
                              color: c.text,
                            ),
                            const SizedBox(width: 6),
                          ],
                          Text(text, style: t.chip.copyWith(color: c.text)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The words being said into the box, as they come in: a bubble on the right
/// like your own messages, the last word still being recognised in grey, and a
/// thin caret that blinks while the microphone listens.
class LiveWordsBubble extends StatelessWidget {
  const LiveWordsBubble({
    super.key,
    required this.text,
    required this.listening,
  });

  final String text;
  final bool listening;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    // Everything up to and including the last space is settled; what follows
    // is the word that may still change.
    final cut = text.lastIndexOf(RegExp(r'\s')) + 1;
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth.isFinite
            ? box.maxWidth
            : MediaQuery.sizeOf(context).width;
        return Align(
          alignment: Alignment.centerRight,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width * 0.84),
            child: _softBubble(
              context,
              key: const Key('live-words-bubble'),
              child: Text.rich(
                key: const Key('live-words-text'),
                TextSpan(
                  children: [
                    if (text.isNotEmpty) ...[
                      TextSpan(
                        text: text.substring(0, cut),
                        style: TextStyle(color: c.text),
                      ),
                      TextSpan(
                        text: text.substring(cut),
                        style: TextStyle(color: c.textSecondary),
                      ),
                    ],
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 2),
                        child: _Caret(blinking: listening),
                      ),
                    ),
                  ],
                ),
                style: t.titleMedium.copyWith(color: c.text),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A thin accent bar 2 wide and 26 high. It blinks once a second while
/// [blinking], unless motion is off, and then it just stays.
class _Caret extends StatefulWidget {
  const _Caret({required this.blinking}) : super(key: const Key('live-caret'));

  final bool blinking;

  @override
  State<_Caret> createState() => _CaretState();
}

class _CaretState extends State<_Caret> with SingleTickerProviderStateMixin {
  late final AnimationController _blink = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_Caret old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (widget.blinking && context.motionEnabled) {
      if (!_blink.isAnimating) _blink.repeat();
    } else {
      _blink.stop();
      _blink.value = 0;
    }
  }

  @override
  void dispose() {
    _blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = context.accent.color;
    return ExcludeSemantics(
      child: SizedBox(
        width: 2,
        height: 26,
        child: AnimatedBuilder(
          animation: _blink,
          builder: (context, child) =>
              Opacity(opacity: _blink.value < 0.5 ? 1 : 0, child: child),
          child: ColoredBox(color: color),
        ),
      ),
    );
  }
}

/// The space under a reply: turns have more room between them than the parts
/// of one reply have (board `.tin.g-soft .msg.ai`).
const double _replyGap = 22;

/// One message of the thread. Yours is a soft orange bubble on the right. A
/// reply has no box: the orb and "Tempo", then the parts in their fixed order:
/// words, songs, music started with Undo, asking back, a draft, then what went
/// wrong. While it works, the steps show with the orb.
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
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth.isFinite
            ? box.maxWidth
            : MediaQuery.sizeOf(context).width;
        return message.role == ChatRole.user
            ? _buildMine(context, width)
            : _buildReply(context, width);
      },
    );
  }

  Widget _buildMine(BuildContext context, double width) {
    final c = context.colors;
    const t = TempoTokens.type;
    if (message.text.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(bottom: TempoTokens.space.xs),
      child: Align(
        alignment: Alignment.centerRight,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width * 0.84),
          child: _softBubble(
            context,
            key: const Key('chat-bubble-me'),
            child: Text(
              message.text,
              style: _weight(
                t.body,
                500,
              ).copyWith(height: 21 / 15, color: c.text),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildReply(BuildContext context, double width) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    // Offline is said once, in the notice above the box, so it is not drawn
    // in the thread.
    final error = message.error?.kind == ChatErrorKind.offline
        ? null
        : message.error;
    final hasWords = message.text.isNotEmpty;
    final hasParts =
        message.cards.isNotEmpty ||
        message.choices != null ||
        message.missing != null ||
        message.drafts.isNotEmpty ||
        message.actions.isNotEmpty;
    // The steps show until the reply finishes (the controller clears them
    // then). With no steps yet it reads "Thinking", unless the words have
    // started.
    final showSteps =
        !message.finished && (message.steps.isNotEmpty || !hasWords);
    final showMark = hasWords || hasParts;
    if (!showMark && !showSteps && error == null) {
      return const SizedBox.shrink();
    }

    // The songs and the other cards keep their own 8 above them.
    return Padding(
      padding: const EdgeInsets.only(bottom: _replyGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showMark)
            Row(
              children: [
                // The thinking orb is the one that moves while it works.
                ExcludeSemantics(
                  child: AssistantOrb(size: 20, still: !isLast || showSteps),
                ),
                SizedBox(width: sp.xs),
                Text(
                  'Tempo',
                  style: t.chip.copyWith(color: c.text.withValues(alpha: 0.8)),
                ),
              ],
            ),
          if (hasWords)
            Padding(
              padding: EdgeInsets.only(top: sp.xxs),
              child: Align(
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: width * 0.94),
                  child: Text(
                    message.text,
                    style: t.body.copyWith(
                      color: c.text.withValues(alpha: 0.94),
                    ),
                  ),
                ),
              ),
            ),
          if (showSteps)
            Padding(
              padding: EdgeInsets.only(top: showMark ? sp.xs : 0),
              child: _Steps(steps: message.steps),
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
            ChoicesBlockView(block: choices, onPlay: onPlay, onNone: onNone),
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
              padding: EdgeInsets.only(top: showMark || showSteps ? sp.xs : 0),
              child: _ErrorCard(
                error: error,
                canRetry: error.retryable && isLast && !busy,
                onRetry: onRetry,
                onUseSearch: onUseSearch,
                onCommand: onCommand,
              ),
            ),
        ],
      ),
    );
  }
}

/// What the assistant is doing while it works, oldest first: a check and the
/// words in grey for each step that is done, then the step it is on, with the
/// thinking orb and a light moving across its words.
class _Steps extends StatelessWidget {
  const _Steps({required this.steps});

  final List<String> steps;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final done = steps.length > 1
        ? steps.sublist(0, steps.length - 1)
        : <String>[];
    final current = steps.isEmpty ? 'Thinking' : steps.last;
    final style = _weight(t.bodySmall, 500);
    return Column(
      key: const Key('assistant-step'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final step in done) ...[
          Row(
            children: [
              SizedBox(
                width: _stepLead,
                child: Align(
                  heightFactor: 1,
                  child: Icon(
                    Icons.check_rounded,
                    size: TempoTokens.size.iconSmall,
                    color: c.textSecondary,
                  ),
                ),
              ),
              SizedBox(width: sp.xs),
              Expanded(
                child: Text(
                  step,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style.copyWith(color: c.textSecondary),
                ),
              ),
            ],
          ),
          SizedBox(height: sp.xs),
        ],
        Row(
          key: const Key('assistant-step-current'),
          children: [
            const ExcludeSemantics(
              child: SizedBox(
                width: _stepLead,
                child: AssistantOrb(
                  size: _stepLead,
                  mood: AssistantOrbMood.thinking,
                ),
              ),
            ),
            SizedBox(width: sp.xs),
            Expanded(
              child: _Shimmer(text: current, style: _weight(style, 600)),
            ),
          ],
        ),
      ],
    );
  }
}

/// The width the check and the orb share, so the words line up.
const double _stepLead = 24;

/// One line of text with a soft light that moves across it, between 62% and
/// full white. With motion off it is plain text.
class _Shimmer extends StatefulWidget {
  const _Shimmer({required this.text, required this.style});

  final String text;
  final TextStyle style;

  @override
  State<_Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<_Shimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.motionEnabled) {
      if (!_sweep.isAnimating) _sweep.repeat();
    } else {
      _sweep.stop();
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Text line(Color color) => Text(
      widget.text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: widget.style.copyWith(color: color),
    );
    if (!context.motionEnabled) return line(c.text);
    final dim = c.text.withValues(alpha: 0.62);
    return AnimatedBuilder(
      animation: _sweep,
      builder: (context, child) => ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (rect) => LinearGradient(
          colors: [dim, c.white, dim],
          stops: const [0.3, 0.5, 0.7],
          transform: _Slide(_sweep.value * 2 - 1),
        ).createShader(rect),
        child: child,
      ),
      child: line(c.white),
    );
  }
}

/// Slides a gradient sideways by [t] widths of the box it paints.
class _Slide extends GradientTransform {
  const _Slide(this.t);

  final double t;

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.translationValues(bounds.width * t, 0, 0);
}

/// What went wrong, as a calm card in the thread: a tinted disc with an icon,
/// what happened in a few words, the detail, and what can be done about it.
class _ErrorCard extends StatelessWidget {
  const _ErrorCard({
    required this.error,
    required this.canRetry,
    required this.onRetry,
    required this.onUseSearch,
    required this.onCommand,
  });

  final ChatError error;
  final bool canRetry;
  final VoidCallback onRetry;
  final VoidCallback onUseSearch;
  final void Function(String text) onCommand;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final limit = error.kind == ChatErrorKind.limit;
    final soft = Color.lerp(c.danger, c.white, 0.3)!;
    final (icon, tint, iconColor, title) = switch (error.kind) {
      ChatErrorKind.unavailable => (
        Icons.wifi_tethering_error_rounded,
        c.danger,
        soft,
        "I can't reach the model right now",
      ),
      ChatErrorKind.busy => (
        Icons.hourglass_empty_rounded,
        c.warn,
        c.warn,
        "I'm a bit busy",
      ),
      ChatErrorKind.limit => (
        Icons.hourglass_bottom_rounded,
        c.warn,
        c.warn,
        "That's all the free answers for today",
      ),
      _ => (
        Icons.wifi_tethering_error_rounded,
        c.danger,
        soft,
        "That didn't work",
      ),
    };
    final search =
        error.kind == ChatErrorKind.unavailable ||
        error.kind == ChatErrorKind.busy ||
        limit;
    final bodyStyle = t.bodySmall.copyWith(color: c.textSecondary);
    const size = Size(48, 44);
    final Widget body = limit
        ? Consumer(
            builder: (context, ref, _) {
              final resetAt = error.resetAt;
              const works = 'Music, search, Pause and Next still work.';
              final now = ref.watch(assistantNowProvider)();
              return Text(
                resetAt == null
                    ? works
                    : '${resetSentence(context, now, resetAt)} $works',
                style: bodyStyle,
              );
            },
          )
        : Text(error.message, style: bodyStyle);

    return DecoratedBox(
      key: const Key('assistant-error'),
      decoration: BoxDecoration(
        color: c.surface1,
        borderRadius: TempoTokens.radius.cardAll,
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DecoratedBox(
              key: const Key('assistant-error-disc'),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: tint.withValues(alpha: TempoTokens.wash.tintTile),
              ),
              child: SizedBox.square(
                dimension: 40,
                child: Center(child: Icon(icon, size: 22, color: iconColor)),
              ),
            ),
            SizedBox(width: sp.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: t.titleSmall.copyWith(color: c.text)),
                  const SizedBox(height: 2),
                  body,
                  if (canRetry || search)
                    Padding(
                      padding: EdgeInsets.only(top: sp.xs),
                      child: Wrap(
                        spacing: sp.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (canRetry)
                            FilledButton(
                              key: const Key('assistant-retry'),
                              style: FilledButton.styleFrom(
                                minimumSize: size,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: onRetry,
                              child: const Text('Try again'),
                            ),
                          if (search)
                            // With nothing to try again, searching is the
                            // main way on, so a used up limit makes it solid.
                            if (limit && !canRetry)
                              FilledButton(
                                key: const Key('assistant-use-search'),
                                style: FilledButton.styleFrom(
                                  minimumSize: size,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: onUseSearch,
                                child: const Text('Use search'),
                              )
                            else
                              TextButton(
                                key: const Key('assistant-use-search'),
                                style: TextButton.styleFrom(
                                  minimumSize: size,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: onUseSearch,
                                child: const Text('Use search'),
                              ),
                          if (limit) CommandChips(onCommand: onCommand),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
