import 'package:flutter/material.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_messages.dart';
import 'package:tempo/src/views/assistant/reset_label.dart';

// The panel's inner padding: the 14 px the board draws under the text is 8 px
// hidden behind the box and 6 px of padding.
const _panelPadding = EdgeInsets.fromLTRB(12, 6, 6, 6);
const _joinDepth = 8.0;
const _iconSize = 22.0;

/// What the person is told above the box, when there is something to tell:
/// offline, the free answers used up, a microphone that is off, a chat that
/// has grown long. One panel at a time, the most pressing first.
class ChatNotices extends StatelessWidget {
  const ChatNotices({
    super.key,
    required this.offline,
    required this.limit,
    required this.limitToldInThread,
    required this.suggestNewChat,
    required this.micNotice,
    required this.canOpenSettings,
    required this.now,
    required this.onCommand,
    required this.onUseSearch,
    required this.onNewChat,
    required this.onOpenSettings,
  });

  final bool offline;

  /// The limit that is in force now, not one that has run out.
  final LimitNotice? limit;

  /// The thread already carries the limit as a card, so it is said only there.
  final bool limitToldInThread;
  final bool suggestNewChat;

  /// Why the microphone is not listening, in the words for the person.
  final String? micNotice;
  final bool canOpenSettings;
  final DateTime now;

  /// Runs a local command by its words ("Pause").
  final void Function(String text) onCommand;
  final VoidCallback onUseSearch;
  final VoidCallback onNewChat;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    if (offline) {
      return NoticePanel(
        key: const Key('assistant-offline-banner'),
        icon: Icons.cloud_off_rounded,
        text:
            "You're offline. The player still takes Pause, Next, Previous and "
            'Shuffle.',
        below: CommandChips(
          commands: const ['Pause', 'Next', 'Previous', 'Shuffle'],
          onCommand: onCommand,
        ),
      );
    }
    if (limit != null && !limitToldInThread) {
      return LimitPanel(
        key: const Key('assistant-limit-banner'),
        back: limitBackLine(context, now, limit!.resetAt),
        onUseSearch: onUseSearch,
        onCommand: onCommand,
      );
    }
    if (micNotice != null) {
      return NoticePanel(
        icon: Icons.mic_off_rounded,
        text: micNotice == 'Microphone is off'
            ? 'Microphone is off. You can still type.'
            : micNotice!,
        action: canOpenSettings
            ? TextButton(
                key: const Key('assistant-mic-settings'),
                onPressed: onOpenSettings,
                child: const Text('Open settings'),
              )
            : null,
      );
    }
    if (suggestNewChat) {
      return NoticePanel(
        key: const Key('assistant-new-chat-hint'),
        icon: Icons.add_comment_outlined,
        text: 'This chat is getting long. A new one gives better answers.',
        action: TextButton(onPressed: onNewChat, child: const Text('New chat')),
        onTap: onNewChat,
      );
    }
    return const SizedBox.shrink();
  }
}

/// "I'm back at 5:00 PM. Music, search, Pause and Next still work."
String limitBackLine(BuildContext context, DateTime now, DateTime? resetAt) {
  final back = resetAt == null
      ? 'back later.'
      : _lowerFirst(resetLabel(context, now, resetAt));
  return "I'm $back Music, search, Pause and Next still work.";
}

String _lowerFirst(String text) =>
    text.isEmpty ? text : text[0].toLowerCase() + text.substring(1);

/// A panel that sits on the top edge of the box, as if it were part of it: a
/// surface a step above the page, rounded at the top only, running a little
/// way behind the box.
class JoinedPanel extends StatelessWidget {
  const JoinedPanel({super.key, required this.child, this.onTap});

  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const radius = BorderRadius.vertical(top: Radius.circular(20));
    final body = Padding(padding: _panelPadding, child: child);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        TempoTokens.size.gutter,
        TempoTokens.space.xxs,
        TempoTokens.size.gutter,
        0,
      ),
      child: Stack(
        // The box is drawn after this panel and covers the part that runs
        // behind it.
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: -_joinDepth,
            height: _joinDepth,
            child: ColoredBox(color: c.surface1),
          ),
          Material(
            color: c.surface1,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: onTap == null ? body : InkWell(onTap: onTap, child: body),
          ),
        ],
      ),
    );
  }
}

/// An icon, a sentence, maybe a button, and maybe a row of chips under them.
class NoticePanel extends StatelessWidget {
  const NoticePanel({
    super.key,
    required this.icon,
    required this.text,
    this.action,
    this.below,
    this.onTap,
  });

  final IconData icon;
  final String text;
  final Widget? action;
  final Widget? below;

  /// The whole panel taps, not only its button.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    return JoinedPanel(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              spacing: sp.sm,
              children: [
                Icon(icon, size: _iconSize, color: c.warn),
                Expanded(
                  child: Text(text, style: t.bodySmall.copyWith(color: c.text)),
                ),
                ?action,
              ],
            ),
          ),
          if (below != null)
            Padding(
              padding: EdgeInsets.only(top: sp.xxs),
              child: below,
            ),
        ],
      ),
    );
  }
}

/// The free answers are used up and the thread has not said so yet (it was
/// learned from the server when the page opened): when they are back, and
/// what still works.
class LimitPanel extends StatelessWidget {
  const LimitPanel({
    super.key,
    required this.back,
    required this.onUseSearch,
    required this.onCommand,
  });

  final String back;
  final VoidCallback onUseSearch;
  final void Function(String text) onCommand;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    return JoinedPanel(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: sp.sm,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: c.warn.withValues(alpha: 0.16),
            ),
            child: SizedBox.square(
              dimension: 40,
              child: Icon(
                Icons.hourglass_bottom_rounded,
                size: _iconSize,
                color: c.warn,
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(top: sp.xxs / 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "That's all the free answers for today",
                    style: t.titleSmall.copyWith(color: c.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    back,
                    style: t.bodySmall.copyWith(color: c.textSecondary),
                  ),
                  SizedBox(height: sp.xs),
                  Wrap(
                    spacing: sp.xs,
                    runSpacing: sp.xxs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      FilledButton(
                        key: const Key('assistant-use-search'),
                        onPressed: onUseSearch,
                        child: const Text('Use search'),
                      ),
                      CommandChips(
                        commands: const ['Pause', 'Next'],
                        onCommand: onCommand,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
