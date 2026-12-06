import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/assistant_orb.dart';
import 'package:tempo/src/widgets/wash.dart';

/// What the Assistant tab shows when the server has no assistant: a dim orb,
/// what is going on, who can change it, and a way on to Search.
///
/// The tab stays so the bar keeps its shape and nobody wonders where it went.
/// [isAdmin] only changes one sentence: an admin is told how to turn it on,
/// anyone else is told whom to ask.
class AssistantOffView extends StatefulWidget {
  const AssistantOffView({
    super.key,
    required this.isAdmin,
    required this.onUseSearch,
  });

  final bool isAdmin;

  /// Goes to Search.
  final VoidCallback onUseSearch;

  @override
  State<AssistantOffView> createState() => _AssistantOffViewState();
}

class _AssistantOffViewState extends State<AssistantOffView> {
  /// The extra line under the buttons is showing.
  bool _whoOpen = false;

  // Gaps and sizes the board draws that the spacing tokens have no step for.
  static const double _gapTitle = 20;
  static const double _gapWords = 6;
  static const double _gapButtons = 20;
  static const double _orbSize = 120;
  static const double _wordsWidth = 300;
  static const double _searchIcon = 20;

  static const _title = 'The assistant is not set up on this server';
  static const _adminWords =
      'An admin can turn it on with a model key in the server settings. '
      'Search, playlists and playback work as usual.';
  static const _memberWords =
      'Ask the person who runs this server to turn it on. '
      'Search, playlists and playback work as usual.';
  static const _whoLine =
      'The admin sets it up on the server itself: a provider and a model key '
      'in the server settings (environment variables), then a restart. '
      'Nothing about your music or your account changes.';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;

    final content = Padding(
      padding: EdgeInsets.symmetric(horizontal: sp.lg, vertical: sp.md),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const ExcludeSemantics(
            child: AssistantOrb(size: _orbSize, mood: AssistantOrbMood.dim),
          ),
          const SizedBox(height: _gapTitle),
          Semantics(
            header: true,
            child: Text(
              _title,
              textAlign: TextAlign.center,
              style: t.titleMedium.copyWith(color: c.text),
            ),
          ),
          const SizedBox(height: _gapWords),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _wordsWidth),
            child: Text(
              widget.isAdmin ? _adminWords : _memberWords,
              textAlign: TextAlign.center,
              style: t.bodySmall.copyWith(color: c.textSecondary),
            ),
          ),
          const SizedBox(height: _gapButtons),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: sp.xs,
            runSpacing: sp.xs,
            children: [
              FilledButton.icon(
                key: const Key('assistant-off-use-search'),
                onPressed: widget.onUseSearch,
                icon: const Icon(Icons.search_rounded, size: _searchIcon),
                label: const Text('Use search'),
              ),
              Semantics(
                expanded: _whoOpen,
                child: TextButton(
                  key: const Key('assistant-off-who'),
                  onPressed: () => setState(() => _whoOpen = !_whoOpen),
                  child: const Text('Who can turn it on?'),
                ),
              ),
            ],
          ),
          AnimatedSize(
            duration: context.motion(const Duration(milliseconds: 200)),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _whoOpen
                ? Padding(
                    padding: EdgeInsets.only(top: sp.sm),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: _wordsWidth),
                      child: Text(
                        _whoLine,
                        key: const Key('assistant-off-who-line'),
                        textAlign: TextAlign.center,
                        style: t.bodySmall.copyWith(color: c.textSecondary),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );

    return AccentWash.header(
      key: const Key('assistant-off'),
      height: TempoTokens.size.washHeight,
      strength: TempoTokens.wash.soft,
      child: SafeArea(
        bottom: false,
        child: LayoutBuilder(
          // Centred when it fits, and scrolls on a short or zoomed screen.
          builder: (context, constraints) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Center(child: content),
            ),
          ),
        ),
      ),
    );
  }
}
