import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_header.dart';
import 'package:tempo/src/views/assistant/reset_label.dart';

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
    required this.onMic,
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
  final VoidCallback onMic;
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
                          hintText: blocked
                              ? blockedHint
                              : busy
                              ? 'Working on it'
                              : 'Ask for a song, album or playlist',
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
                      _RoundButton(
                        key: const Key('assistant-mic'),
                        tooltip: 'Speak',
                        icon: Icons.mic_rounded,
                        background: c.surface3,
                        foreground: c.textSecondary,
                        onPressed: onMic,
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

/// What takes the place of the box while the microphone is on: Cancel, a
/// sound line that follows the voice, "Music paused" when it is, and Done.
class ListeningStrip extends StatelessWidget {
  const ListeningStrip({
    super.key,
    required this.level,
    required this.musicPaused,
    required this.onCancel,
    required this.onDone,
  });

  /// How loud the voice is, 0 to 1.
  final double level;
  final bool musicPaused;
  final VoidCallback onCancel;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final accent = context.accent;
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
            padding: EdgeInsets.fromLTRB(sp.xxs, sp.xxs, 6, sp.xxs),
            child: Row(
              spacing: sp.xs,
              children: [
                IconButton(
                  key: const Key('assistant-dictate-cancel'),
                  tooltip: 'Cancel',
                  onPressed: onCancel,
                  color: c.textSecondary,
                  icon: const Icon(Icons.close_rounded),
                ),
                Expanded(child: _SoundLine(level: level)),
                if (musicPaused)
                  Text(
                    'Music paused',
                    style: t.bodySmall.copyWith(color: c.onWash),
                  ),
                _RoundButton(
                  key: const Key('assistant-dictate-done'),
                  tooltip: 'Done',
                  icon: Icons.check_rounded,
                  background: accent.color,
                  foreground: accent.onColor,
                  onPressed: onDone,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// About eighteen thin bars in the accent. They rise with the voice and sit
/// flat when it is quiet, or when motion is off.
class _SoundLine extends StatefulWidget {
  const _SoundLine({required this.level});

  final double level;

  @override
  State<_SoundLine> createState() => _SoundLineState();
}

class _SoundLineState extends State<_SoundLine> {
  // The shape of the bars at full volume, as the board draws them.
  static const _shape = [
    5.0, 9.0, 14.0, 20.0, 12.0, 8.0, 16.0, 22.0, 13.0, //
    7.0, 11.0, 18.0, 9.0, 6.0, 14.0, 19.0, 10.0, 6.0,
  ];
  static const _flat = 4.0;
  static const _barMaxWidth = 6.0;
  static const _barMinWidth = 2.0;
  static const _gap = 3.0;
  static const _height = 28.0;

  // The bars shift along as the voice changes, so the line moves like sound
  // and does not just swell.
  int _shift = 0;

  @override
  void didUpdateWidget(_SoundLine old) {
    super.didUpdateWidget(old);
    if (widget.level != old.level && widget.level > 0) _shift++;
  }

  @override
  Widget build(BuildContext context) {
    final accent = context.accent.color;
    final level = context.motionEnabled ? widget.level.clamp(0.0, 1.0) : 0.0;
    final glide = context.motion(const Duration(milliseconds: 120));
    return ExcludeSemantics(
      child: SizedBox(
        height: _height,
        child: LayoutBuilder(
          builder: (context, box) {
            // A big font leaves the line little room: draw only the bars
            // that fit, each at least 2 wide with the gap between them.
            final room = box.maxWidth.isFinite ? box.maxWidth : 1000.0;
            final bars = ((room + _gap) / (_barMinWidth + _gap)).floor().clamp(
              0,
              _shape.length,
            );
            return Row(
              spacing: _gap,
              children: [
                for (var i = 0; i < bars; i++)
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: _barMaxWidth,
                        ),
                        child: AnimatedContainer(
                          key: Key('assistant-wave-$i'),
                          duration: glide,
                          height:
                              _flat +
                              (_shape[(i + _shift) % _shape.length] - _flat) *
                                  level,
                          decoration: BoxDecoration(
                            color: accent,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
