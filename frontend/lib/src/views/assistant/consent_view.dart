import 'package:flutter/material.dart';
import 'package:tempo/src/assistant/status.dart';
import 'package:tempo/src/theme/theme.dart';

/// What the assistant sends, and to whom, in the server's own words. Shown
/// before the first message, and again only if the server changes its text.
class ConsentView extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final accent = context.accent.color;
    final gutter = TempoTokens.size.gutter;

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
                        Icons.auto_awesome_rounded,
                        size: TempoTokens.size.iconLarge,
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
                      SizedBox(height: sp.sm),
                      Text(consent.text, style: t.body.copyWith(color: c.text)),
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
                      onPressed: onAccept,
                      child: const Text('Agree and continue'),
                    ),
                    TextButton(
                      key: const Key('assistant-consent-decline'),
                      onPressed: onDecline,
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
