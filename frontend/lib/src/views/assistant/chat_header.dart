import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/assistant_orb.dart';

/// The name of the service that answers, for the words on the page: "Gemini",
/// "OpenAI", "Ollama", or the server's own word with a capital for any other.
/// Null when the server has not said.
String? assistantProviderName(String? provider) {
  final word = provider?.trim() ?? '';
  if (word.isEmpty) return null;
  return switch (word.toLowerCase()) {
    'gemini' => 'Gemini',
    'openai' => 'OpenAI',
    'ollama' => 'Ollama',
    _ => word[0].toUpperCase() + word.substring(1),
  };
}

// The orb is 34 in a 48 button: the button starts 7 before the page margin so
// the orb lines up with the other pages, and the title sits 6 after it.
const _orbInset = 7.0;
const _orbGap = 6.0;
const _rowPadding = 6.0;

/// The live orb as a button that opens voice mode: [size] is the orb, the tap
/// area is [width] by [height].
class VoiceModeButton extends StatelessWidget {
  const VoiceModeButton({
    super.key,
    required this.size,
    required this.width,
    required this.height,
    required this.onTap,
    this.mood = AssistantOrbMood.idle,
    this.level = 0,
  });

  final double size;
  final double width;
  final double height;
  final VoidCallback onTap;
  final AssistantOrbMood mood;
  final double level;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Voice mode',
      excludeSemantics: true,
      onTap: onTap,
      child: InkResponse(
        onTap: onTap,
        radius: width / 2,
        child: SizedBox(
          width: width,
          height: height,
          child: Center(
            child: AssistantOrb(size: size, mood: mood, level: level),
          ),
        ),
      ),
    );
  }
}

/// The top of the chat page, in one row: the live orb (tap it for voice mode),
/// the title with who answers under it, History, and New chat once there is
/// something to start over from.
class ChatHeader extends StatelessWidget {
  const ChatHeader({
    super.key,
    required this.providerName,
    required this.listening,
    required this.orbMood,
    required this.level,
    required this.showNewChat,
    required this.onVoice,
    required this.onHistory,
    required this.onNewChat,
  });

  /// Who answers, as [assistantProviderName] gives it.
  final String? providerName;

  /// The microphone is on: the line under the title says so.
  final bool listening;
  final AssistantOrbMood orbMood;

  /// How loud the voice is, 0 to 1, while listening.
  final double level;
  final bool showNewChat;
  final VoidCallback onVoice;
  final VoidCallback onHistory;
  final VoidCallback onNewChat;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final line = listening
        ? 'Listening'
        : providerName == null
        ? 'Via your server'
        : '$providerName, via your server';
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 60),
      child: Padding(
        // The orb button is 48 wide with a 34 orb, so it starts 7 px before
        // the page margin and the orb itself lines up with the other pages.
        padding: EdgeInsets.fromLTRB(
          TempoTokens.size.gutter - _orbInset,
          _rowPadding,
          sp.xxs,
          _rowPadding,
        ),
        child: Row(
          children: [
            VoiceModeButton(
              key: const Key('assistant-voice'),
              size: 34,
              width: TempoTokens.size.minTouch,
              height: TempoTokens.size.minTouch,
              mood: orbMood,
              level: level,
              onTap: onVoice,
            ),
            const SizedBox(width: _orbGap),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      'Assistant',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.titleMedium.copyWith(color: c.text),
                    ),
                  ),
                  Text(
                    line,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.caption.copyWith(color: c.onWashMuted),
                  ),
                ],
              ),
            ),
            IconButton(
              key: const Key('assistant-history'),
              tooltip: 'History',
              onPressed: onHistory,
              color: c.onWash,
              icon: const Icon(Icons.history_rounded),
            ),
            if (showNewChat)
              IconButton(
                key: const Key('assistant-new-chat'),
                tooltip: 'New chat',
                onPressed: onNewChat,
                icon: const Icon(Icons.add_comment_outlined),
              ),
          ],
        ),
      ),
    );
  }
}
