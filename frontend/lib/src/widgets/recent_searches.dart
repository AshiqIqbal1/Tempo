import 'package:flutter/material.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/section_header.dart';

/// The last searches, shown under the search box before anything is typed:
/// a title with Clear at the right, then a row for each search.
///
/// Tapping a row runs that search ([onSearch]); the arrow at the end of the
/// row only puts the words back in the box ([onFill]), to be changed first.
/// It does not scroll by itself, so the caller puts it in a scroll view, and
/// it shows nothing at all when [queries] is empty.
class RecentSearchesList extends StatelessWidget {
  const RecentSearchesList({
    super.key,
    required this.queries,
    required this.onSearch,
    required this.onFill,
    required this.onClear,
  });

  final List<String> queries;
  final ValueChanged<String> onSearch;
  final ValueChanged<String> onFill;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    if (queries.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          title: 'Recent searches',
          actionLabel: 'Clear',
          onAction: onClear,
          actionKey: const Key('recent-clear'),
        ),
        for (var i = 0; i < queries.length; i++)
          _RecentRow(
            key: Key('recent-row-$i'),
            fillKey: Key('recent-fill-$i'),
            query: queries[i],
            onSearch: () => onSearch(queries[i]),
            onFill: () => onFill(queries[i]),
          ),
      ],
    );
  }
}

class _RecentRow extends StatelessWidget {
  const _RecentRow({
    super.key,
    required this.fillKey,
    required this.query,
    required this.onSearch,
    required this.onFill,
  });

  final Key fillKey;
  final String query;
  final VoidCallback onSearch;
  final VoidCallback onFill;

  static const _iconSize = 22.0;
  static const _rowHeight = 56.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const z = TempoTokens.size;
    return Row(
      children: [
        // Everything left of the arrow runs the search. The padding sits
        // inside the tap area so the gutter answers too.
        Expanded(
          child: Semantics(
            button: true,
            label: query,
            excludeSemantics: true,
            onTap: onSearch,
            child: InkWell(
              onTap: onSearch,
              excludeFromSemantics: true,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: _rowHeight),
                child: Padding(
                  padding: EdgeInsetsDirectional.only(start: z.gutter),
                  child: Row(
                    children: [
                      Icon(
                        Icons.history_rounded,
                        size: _iconSize,
                        color: c.textSecondary,
                      ),
                      SizedBox(width: TempoTokens.space.md),
                      Expanded(
                        child: Text(
                          query,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TempoTokens.type.body.copyWith(color: c.text),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsetsDirectional.only(end: TempoTokens.space.xs),
          child: IconButton(
            key: fillKey,
            tooltip: 'Put "$query" in the search box',
            onPressed: onFill,
            padding: EdgeInsets.zero,
            constraints: BoxConstraints.tightFor(
              width: z.minTouch,
              height: z.minTouch,
            ),
            icon: Icon(
              Icons.north_west_rounded,
              size: _iconSize,
              color: c.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}
