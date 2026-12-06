import 'package:flutter/material.dart';
import 'package:tempo/src/assistant/status.dart';
import 'package:tempo/src/theme/theme.dart';

/// What the assistant sends, and to whom, in the server's own words. Shown
/// before the first message, and again only if the server changes its text.
///
/// It opens short: one sentence, a Sent card, a Never sent card and the
/// warning, so it fits a phone without scrolling. "Read the full note" opens
/// the server's whole text and both lists in place.
class ConsentView extends StatefulWidget {
  const ConsentView({
    super.key,
    required this.consent,
    required this.onAccept,
    required this.onDecline,
  });

  final AssistantConsent consent;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  @override
  State<ConsentView> createState() => _ConsentViewState();
}

// The board draws these three; the size and spacing tokens have no step for
// them.
const double _lockSize = 32;
const double _summaryGap = 10;
const double _cardPaddingVertical = 14;

class _ConsentViewState extends State<ConsentView> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final consent = widget.consent;
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final accent = context.accent.color;
    final gutter = TempoTokens.size.gutter;

    // An older server sends no short note: its text stands in for the
    // sentence, and the full lists stand in for the two short lines. With no
    // sentence of its own there is nothing more behind the button.
    final summary = consent.summary ?? consent.text;
    final hasMore = consent.summary != null;
    final sentLine =
        consent.sentShort ??
        (consent.sent.isEmpty ? null : consent.sent.join('\n'));
    final notSentLine =
        consent.notSentShort ??
        (consent.notSent.isEmpty ? null : consent.notSent.join('\n'));
    final warning = consent.warning;

    Widget card(Key key, IconData icon, String label, String line) {
      return Padding(
        padding: EdgeInsets.only(top: sp.sm),
        child: SizedBox(
          width: double.infinity,
          child: DecoratedBox(
            key: key,
            decoration: BoxDecoration(
              color: c.surface2,
              borderRadius: TempoTokens.radius.cardAll,
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                vertical: _cardPaddingVertical,
                horizontal: sp.md,
              ),
              child: MergeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          icon,
                          size: TempoTokens.size.iconSmall,
                          color: accent,
                        ),
                        SizedBox(width: sp.xs),
                        Expanded(
                          child: Text(
                            label,
                            style: t.titleSmall.copyWith(color: c.text),
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: sp.xxs),
                    Text(
                      line,
                      style: t.bodySmall.copyWith(color: c.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget list(String title, IconData icon, List<String> items) {
      if (items.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.only(top: sp.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                title.toUpperCase(),
                style: t.label.copyWith(color: c.textSecondary),
              ),
            ),
            SizedBox(height: sp.xxs),
            for (final item in items)
              Padding(
                padding: EdgeInsets.only(top: sp.xxs),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(icon, size: TempoTokens.size.iconSmall, color: accent),
                    SizedBox(width: sp.xs),
                    Expanded(
                      child: Text(item, style: t.body.copyWith(color: c.text)),
                    ),
                  ],
                ),
              ),
          ],
        ),
      );
    }

    return SafeArea(
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: TempoTokens.size.maxContentWidth,
          ),
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(gutter, sp.lg, gutter, sp.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.lock_outline_rounded,
                        size: _lockSize,
                        color: accent,
                      ),
                      SizedBox(height: sp.sm),
                      Semantics(
                        header: true,
                        child: Text(
                          'Before you start',
                          style: t.titleLarge.copyWith(color: c.text),
                        ),
                      ),
                      SizedBox(height: _summaryGap),
                      Text(summary, style: t.body.copyWith(color: c.text)),
                      if (sentLine != null)
                        card(
                          const Key('assistant-consent-sent'),
                          Icons.arrow_upward_rounded,
                          'Sent',
                          sentLine,
                        ),
                      if (notSentLine != null)
                        card(
                          const Key('assistant-consent-not-sent'),
                          Icons.block_rounded,
                          'Never sent',
                          notSentLine,
                        ),
                      if (warning != null) ...[
                        SizedBox(height: sp.sm),
                        Text(
                          warning,
                          style: t.bodySmall.copyWith(color: c.textSecondary),
                        ),
                      ],
                      if (hasMore) ...[
                        SizedBox(height: sp.xxs),
                        Semantics(
                          expanded: _open,
                          child: TextButton.icon(
                            key: const Key('assistant-consent-more'),
                            onPressed: () => setState(() => _open = !_open),
                            iconAlignment: IconAlignment.end,
                            style: TextButton.styleFrom(
                              foregroundColor: accent,
                              padding: EdgeInsets.zero,
                            ),
                            icon: Icon(
                              _open
                                  ? Icons.expand_less_rounded
                                  : Icons.expand_more_rounded,
                              size: TempoTokens.size.iconSmall,
                              color: accent,
                            ),
                            label: Text(
                              _open
                                  ? 'Hide the full note'
                                  : 'Read the full note',
                            ),
                          ),
                        ),
                        if (_open) ...[
                          SizedBox(height: sp.xxs),
                          Text(
                            consent.text,
                            style: t.body.copyWith(color: c.text),
                          ),
                          list(
                            'What is sent',
                            Icons.arrow_upward_rounded,
                            consent.sent,
                          ),
                          list(
                            'What is not sent',
                            Icons.block_rounded,
                            consent.notSent,
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(gutter, sp.xs, gutter, sp.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton(
                      key: const Key('assistant-consent-accept'),
                      onPressed: widget.onAccept,
                      child: const Text('Agree and continue'),
                    ),
                    TextButton(
                      key: const Key('assistant-consent-decline'),
                      onPressed: widget.onDecline,
                      child: const Text('Not now'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
