import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/theme/theme.dart';

/// The buttons that act on the whole queue: Shuffle, Repeat and Clear, three
/// equal pills in a row. Shuffle and Repeat show their state from the player
/// and turn to the accent when on. Clear asks before it empties the queue.
///
/// The sheet redraws itself from the handler's streams, so nothing here has
/// to tell it that the queue changed.
class QueueTools extends StatelessWidget {
  const QueueTools({super.key, required this.handler});

  final TempoAudioHandler handler;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    const z = TempoTokens.size;
    final player = handler.player;

    return Padding(
      key: const Key('queue-tools'),
      padding: EdgeInsets.fromLTRB(z.gutter, sp.xs, z.gutter, 0),
      child: SizedBox(
        height: z.buttonHeight,
        child: Row(
          children: [
            Expanded(
              child: StreamBuilder<bool>(
                stream: player.shuffleModeEnabledStream,
                builder: (context, snap) {
                  final on = snap.data ?? false;
                  return _Pill(
                    key: const Key('queue-shuffle'),
                    icon: Icons.shuffle_rounded,
                    label: 'Shuffle',
                    highlighted: on,
                    toggled: on,
                    onTap: handler.toggleShuffle,
                  );
                },
              ),
            ),
            SizedBox(width: sp.xs),
            Expanded(
              child: StreamBuilder<LoopMode>(
                stream: player.loopModeStream,
                builder: (context, snap) {
                  final mode = snap.data ?? LoopMode.off;
                  return _Pill(
                    key: const Key('queue-repeat'),
                    icon: mode == LoopMode.one
                        ? Icons.repeat_one_rounded
                        : Icons.repeat_rounded,
                    label: 'Repeat',
                    highlighted: mode != LoopMode.off,
                    value: _words(mode),
                    onTap: handler.cycleLoopMode,
                  );
                },
              ),
            ),
            SizedBox(width: sp.xs),
            Expanded(
              child: _Pill(
                key: const Key('queue-clear'),
                icon: Icons.delete_sweep_rounded,
                label: 'Clear',
                onTap: () => _confirmClear(context),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The repeat mode as a screen reader says it.
  static String _words(LoopMode mode) => switch (mode) {
    LoopMode.off => 'off',
    LoopMode.all => 'all',
    LoopMode.one => 'one',
  };

  /// Clearing stops the music, so it asks first. Cancel, or a tap outside the
  /// dialog, leaves the queue as it is.
  Future<void> _confirmClear(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final c = dialogContext.colors;
        return AlertDialog(
          title: const Text('Clear the queue?'),
          content: const Text(
            'This stops the music and takes every song out of the queue.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const Key('confirm-clear-queue'),
              style: FilledButton.styleFrom(
                backgroundColor: c.danger,
                foregroundColor: c.onAccentDark,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Clear'),
            ),
          ],
        );
      },
    );
    if (confirmed == true) await handler.clearQueue();
  }
}

/// One round button: icon, then its name. The name shrinks before it would
/// overflow (large text on a narrow phone); the icon never does.
class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.highlighted = false,
    this.toggled,
    this.value,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// Draws the icon and name in the accent instead of the text colour.
  final bool highlighted;

  /// On or off for a switch-like button; null when it is not one.
  final bool? toggled;

  /// What a screen reader adds after the label (the repeat mode).
  final String? value;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    const z = TempoTokens.size;
    final c = context.colors;
    final color = highlighted ? context.accent.color : c.text;

    return Semantics(
      button: true,
      label: label,
      value: value,
      toggled: toggled,
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: c.surface2,
        borderRadius: TempoTokens.radius.pillAll,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: sp.xs),
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: z.icon, color: color),
                  SizedBox(width: sp.xs),
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        maxLines: 1,
                        style: TempoTokens.type.chip.copyWith(color: color),
                      ),
                    ),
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
