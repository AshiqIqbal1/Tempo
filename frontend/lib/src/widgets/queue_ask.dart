import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/ask_request.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/theme/theme.dart';

// Sizes from the design board that the tokens have no name for.
const _iconTile = 40.0;
const _gap = 10.0;
const _padRight = 14.0;
const _buttonPad = 20.0;

/// The card after the last song of the Queue sheet: ask the assistant for more
/// songs like the ones coming up. Asking only puts the question in the
/// assistant's message box and takes the person there; they press send.
///
/// It draws nothing when the assistant is not available on this server.
class QueueAskCard extends ConsumerWidget {
  const QueueAskCard({super.key, required this.tracks});

  /// The songs coming up, which the question names.
  final List<TrackModel> tracks;

  void _ask(BuildContext context, WidgetRef ref) {
    ref.read(assistantAskProvider.notifier).ask(queueAskPrompt(tracks));
    // The queue sheet and the player sheet sit above the app shell, which is
    // where the Ask tab opens.
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final available = ref.watch(
      assistantAvailabilityProvider.select((a) => a.visible),
    );
    if (!available) return const SizedBox.shrink();
    final c = context.colors;
    final accent = context.accent;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final gutter = TempoTokens.size.gutter;
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, sp.md, gutter, 0),
      child: DecoratedBox(
        key: const Key('queue-ask-card'),
        decoration: BoxDecoration(
          color: c.surface2,
          borderRadius: TempoTokens.radius.cardAll,
        ),
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            sp.md,
            sp.md,
            _padRight,
            sp.md,
          ),
          child: Row(
            children: [
              SizedBox.square(
                dimension: _iconTile,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Color.alphaBlend(
                      accent.color.withValues(alpha: TempoTokens.wash.tintSoft),
                      c.surface2,
                    ),
                  ),
                  child: Center(
                    child: Icon(
                      Icons.auto_awesome_rounded,
                      size: TempoTokens.size.icon,
                      color: accent.color,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: _gap),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Want more like these?',
                      style: t.titleSmall.copyWith(color: c.text),
                    ),
                    Text(
                      'Ask for songs that fit the queue',
                      style: t.bodySmall.copyWith(color: c.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: _gap),
              FilledButton(
                key: const Key('queue-ask-button'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: _buttonPad),
                ),
                onPressed: () => _ask(context, ref),
                // The word on the button is short; a screen reader gets what
                // it does.
                child: Semantics(
                  label: 'Ask the assistant for more songs',
                  excludeSemantics: true,
                  child: const Text('Ask'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
