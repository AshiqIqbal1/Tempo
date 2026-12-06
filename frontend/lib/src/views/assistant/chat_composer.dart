import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_header.dart';
import 'package:tempo/src/views/assistant/reset_label.dart';
import 'package:tempo/src/widgets/hold_to_talk.dart';

/// Why the box cannot take free text, if it cannot.
enum ComposerBlock { none, offline, limit }

/// "Ask again at 5:00 PM", "Ask again tomorrow at 1:00 AM", or "Ask again
/// later" when no time is known.
String askAgainLabel(BuildContext context, DateTime now, DateTime? resetAt) {
  if (resetAt == null) return 'Ask again later';
  var when = resetLabel(context, now, resetAt).trim();
  if (when.startsWith('Back ')) when = when.substring('Back '.length);
  if (when.endsWith('.')) when = when.substring(0, when.length - 1);
  return 'Ask again $when';
}

const _pillHeight = 56.0;
const _buttonSize = 44.0;
const _orbSize = 42.0;
const _orbTapWidth = 48.0;

/// A round 44 px button, drawn in [background].
class _RoundButton extends StatelessWidget {
  const _RoundButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.background,
    required this.foreground,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final Color background;
  final Color foreground;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton.filled(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon),
      iconSize: TempoTokens.size.icon,
      style: IconButton.styleFrom(
        backgroundColor: background,
        foregroundColor: foreground,
        minimumSize: const Size.square(_buttonSize),
        fixedSize: const Size.square(_buttonSize),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}

/// The box: one pill with the field, the microphone and the voice mode orb.
///
/// Once there is text the orb gives way to a send arrow. While a reply is on
/// its way both give way to Stop. When free text cannot be sent the field is
/// shut and says why, with no microphone and no orb.
class ChatComposer extends StatelessWidget {
  const ChatComposer({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.maxChars,
    required this.busy,
    required this.block,
    required this.blockedHint,
    required this.onSubmit,
    required this.onStop,
    required this.micListening,
    required this.onMicDown,
    required this.onMicUp,
    required this.onMicCancel,
    required this.onMicTap,
    required this.onMicToggle,
    required this.onVoice,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final int maxChars;
  final bool busy;
  final ComposerBlock block;

  /// What the shut field says: "Ask again when you are back online".
  final String blockedHint;
  final VoidCallback onSubmit;
  final VoidCallback onStop;

  /// The microphone is on: the button shows it.
  final bool micListening;

  /// The microphone is held to talk: a finger down, up, taken away, a tap, and
  /// a screen reader's start and stop.
  final VoidCallback onMicDown;
  final VoidCallback onMicUp;
  final VoidCallback onMicCancel;
  final VoidCallback onMicTap;
  final VoidCallback onMicToggle;
  final VoidCallback onVoice;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final accent = context.accent;
    final blocked = block != ComposerBlock.none;
    return Padding(
      padding: EdgeInsets.fromLTRB(sp.sm, 0, sp.sm, sp.xs),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: _pillHeight),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: c.surface2,
            borderRadius: TempoTokens.radius.heroAll,
          ),
          child: Padding(
            padding: EdgeInsets.fromLTRB(sp.md, 6, 6, 6),
            child: ListenableBuilder(
              listenable: controller,
              builder: (context, _) {
                final hasText = controller.text.trim().isNotEmpty;
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  spacing: sp.xs,
                  children: [
                    if (blocked)
                      SizedBox(
                        height: _buttonSize,
                        child: Icon(
                          block == ComposerBlock.offline
                              ? Icons.cloud_off_rounded
                              : Icons.hourglass_bottom_rounded,
                          size: 20,
                          color: c.textSecondary,
                        ),
                      ),
                    Expanded(
                      child: TextField(
                        key: const Key('assistant-input'),
                        controller: controller,
                        focusNode: focusNode,
                        enabled: !blocked,
                        minLines: 1,
                        maxLines: 5,
                        maxLength: maxChars,
                        maxLengthEnforcement: MaxLengthEnforcement.enforced,
                        keyboardType: TextInputType.multiline,
                        textInputAction: TextInputAction.send,
                        textCapitalization: TextCapitalization.sentences,
                        onSubmitted: (_) => onSubmit(),
                        style: t.body.copyWith(color: c.text),
                        decoration: InputDecoration(
                          // The app's fields are filled pills with a faint
                          // hint. This one sits in the pill already, and its
                          // hint is the readable grey.
                          filled: false,
                          isDense: true,
                          border: InputBorder.none,
                          counterText: '',
                          contentPadding: EdgeInsets.symmetric(vertical: 11),
                          hintText: blocked ? blockedHint : 'Ask for music',
                          hintStyle: t.body.copyWith(color: c.textSecondary),
                        ),
                      ),
                    ),
                    if (busy)
                      _RoundButton(
                        key: const Key('assistant-stop'),
                        tooltip: 'Stop',
                        icon: Icons.stop_rounded,
                        background: accent.color,
                        foreground: accent.onColor,
                        onPressed: onStop,
                      )
                    else if (!blocked) ...[
                      HoldToTalkButton(
                        key: const Key('assistant-mic'),
                        listening: micListening,
                        onDown: onMicDown,
                        onUp: onMicUp,
                        onCancel: onMicCancel,
                        onTap: onMicTap,
                        onToggle: onMicToggle,
                        diameter: _buttonSize,
                        idleFill: c.surface3,
                        idleIcon: c.textSecondary,
                      ),
                      if (hasText)
                        _RoundButton(
                          key: const Key('assistant-send'),
                          tooltip: 'Send',
                          icon: Icons.arrow_upward_rounded,
                          background: accent.color,
                          foreground: accent.onColor,
                          onPressed: onSubmit,
                        )
                      else
                        VoiceModeButton(
                          key: const Key('assistant-voice-box'),
                          size: _orbSize,
                          width: _orbTapWidth,
                          height: _buttonSize,
                          onTap: onVoice,
                        ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
