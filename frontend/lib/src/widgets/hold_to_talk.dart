import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/hold_to_talk_session.dart';

/// The microphone of the Search box: hold it to talk, let go to search.
///
/// It reads raw touches, so a finger that slides off the button before it
/// lifts still counts as a release. A touch the system takes away reports
/// [onCancel].
///
/// For a screen reader the button carries a long press action, which starts
/// and stops listening, and a tap action, which does the same while a screen
/// reader is on and otherwise only gives the hint.
class HoldToTalkButton extends StatefulWidget {
  const HoldToTalkButton({
    super.key,
    required this.listening,
    required this.onDown,
    required this.onUp,
    required this.onCancel,
    required this.onTap,
    required this.onToggle,
    this.diameter = 40,
    this.idleFill,
    this.idleIcon,
  });

  /// The microphone is on: the button shows it.
  final bool listening;

  /// A finger came down on the button.
  final VoidCallback onDown;

  /// The finger lifted, wherever it was by then.
  final VoidCallback onUp;

  /// The system took the touch away.
  final VoidCallback onCancel;

  /// A screen reader tapped the button.
  final VoidCallback onTap;

  /// A screen reader long pressed the button, or tapped it while one is on.
  final VoidCallback onToggle;

  /// The size of the round button, at least a touch target around it.
  final double diameter;

  /// The fill while not listening. Clear when null.
  final Color? idleFill;

  /// The icon while not listening. The inverse surface's text when null.
  final Color? idleIcon;

  @override
  State<HoldToTalkButton> createState() => _HoldToTalkButtonState();
}

class _HoldToTalkButtonState extends State<HoldToTalkButton> {
  static void _nothing() {}

  /// The finger that is down, so a second one does not start another hold.
  int? _pointer;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accent = context.accent;
    final reader = MediaQuery.maybeAccessibleNavigationOf(context) ?? false;
    final listening = widget.listening;

    return Semantics(
      container: true,
      button: true,
      label: 'Hold to talk',
      value: listening ? 'Listening' : null,
      onTap: reader ? widget.onToggle : widget.onTap,
      onLongPress: widget.onToggle,
      child: ExcludeSemantics(
        // The field around the button reads taps and long presses too. These
        // two take them first, so the field does not move its cursor, select
        // a word or open the keyboard under the finger that is holding.
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: _nothing,
          onLongPress: _nothing,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (e) {
              if (_pointer != null) return;
              _pointer = e.pointer;
              widget.onDown();
            },
            onPointerUp: (e) {
              if (e.pointer != _pointer) return;
              _pointer = null;
              widget.onUp();
            },
            onPointerCancel: (e) {
              if (e.pointer != _pointer) return;
              _pointer = null;
              widget.onCancel();
            },
            // A long press on the button must not pop the tooltip over the
            // finger that is holding it.
            child: Tooltip(
              message: 'Hold to talk',
              triggerMode: TooltipTriggerMode.manual,
              child: SizedBox.square(
                dimension: TempoTokens.size.minTouch,
                child: Center(
                  child: AnimatedContainer(
                    duration: context.motion(const Duration(milliseconds: 150)),
                    width: widget.diameter,
                    height: widget.diameter,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: listening
                          ? accent.color
                          : widget.idleFill ?? Colors.transparent,
                    ),
                    child: Icon(
                      Icons.mic_rounded,
                      color: listening
                          ? accent.onColor
                          : widget.idleIcon ?? c.onInverseSurface,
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

/// The line under the box: "Listening...", "Hold to talk", or why nothing was
/// heard, with a way to settings when the microphone is off.
class HoldNote extends StatelessWidget {
  const HoldNote({
    super.key,
    required this.text,
    required this.icon,
    this.onSettings,
    this.settingsKey = const Key('search-mic-settings'),
  });

  final String text;
  final IconData icon;

  /// Shows an Open settings button.
  final VoidCallback? onSettings;

  /// The key of the Open settings button.
  final Key settingsKey;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;
    final settings = onSettings;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          TempoTokens.size.gutter + sp.sm,
          sp.sm,
          TempoTokens.size.gutter,
          0,
        ),
        child: Row(
          spacing: sp.xs,
          children: [
            ExcludeSemantics(
              child: Icon(icon, size: 18, color: c.textSecondary),
            ),
            Expanded(
              child: Text(
                text,
                style: t.bodySmall.copyWith(color: c.textSecondary),
              ),
            ),
            if (settings != null)
              TextButton(
                key: settingsKey,
                onPressed: settings,
                child: const Text('Open settings'),
              ),
          ],
        ),
      ),
    );
  }
}

/// [HoldNote] for [note], or nothing. It opens and closes smoothly so the page
/// does not jump.
class HoldNoteLine extends StatelessWidget {
  const HoldNoteLine({
    super.key,
    required this.note,
    required this.onSettings,
    this.settingsKey = const Key('search-mic-settings'),
  });

  final HoldMessage? note;
  final VoidCallback onSettings;
  final Key settingsKey;

  @override
  Widget build(BuildContext context) {
    final note = this.note;
    return AnimatedSize(
      duration: context.motion(const Duration(milliseconds: 150)),
      alignment: Alignment.topCenter,
      child: note == null
          ? const SizedBox(width: double.infinity)
          : HoldNote(
              text: note.text,
              icon: note.icon,
              onSettings: note.settings ? onSettings : null,
              settingsKey: settingsKey,
            ),
    );
  }
}
