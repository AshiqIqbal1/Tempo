import 'package:flutter/material.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/events.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_card_parts.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/format.dart';

// The board's own sizes for the draft card.
const double _mosaicSize = 84;
const double _cardRadius = 22;
const double _listRowHeight = 48;
const int _rowsBeforeScroll = 6;

/// A playlist the assistant drafted, shown before anything is saved: a cover
/// mosaic, the name and size, Play preview and Show all, then Save playlist
/// and a quiet Discard. Nothing is saved until Save is tapped.
class DraftCardTile extends StatefulWidget {
  const DraftCardTile({
    super.key,
    required this.draft,
    required this.onSave,
    required this.onDiscard,
    required this.onPlay,
  });

  final DraftCard draft;
  final VoidCallback onSave;
  final VoidCallback onDiscard;
  final VoidCallback onPlay;

  @override
  State<DraftCardTile> createState() => _DraftCardTileState();
}

class _DraftCardTileState extends State<DraftCardTile> {
  bool _showAll = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const sp = TempoTokens.space;
    final draft = widget.draft;
    final id = draft.draftId;
    final open =
        draft.status == DraftStatus.pending ||
        draft.status == DraftStatus.failed;
    final canPlay =
        (open || draft.status == DraftStatus.saved) && draft.tracks.isNotEmpty;
    final listing = canPlay && _showAll;
    return Padding(
      padding: EdgeInsets.only(top: sp.xs),
      child: DecoratedBox(
        key: Key('draft-card-$id'),
        decoration: BoxDecoration(
          color: c.surface2,
          borderRadius: BorderRadius.circular(_cardRadius),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _DraftHeader(draft: draft, showTag: open),
              if (canPlay) ...[
                SizedBox(height: sp.sm),
                Wrap(
                  spacing: sp.xs,
                  runSpacing: sp.xs,
                  children: [
                    CardPill(
                      key: Key('draft-play-$id'),
                      kind: PillKind.ghost,
                      icon: Icons.play_arrow_rounded,
                      label: 'Play preview',
                      onTap: widget.onPlay,
                    ),
                    CardPill(
                      key: Key('draft-show-all-$id'),
                      kind: PillKind.ghost,
                      icon: _showAll
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      label: _showAll
                          ? 'Hide'
                          : 'Show all ${draft.tracks.length}',
                      onTap: () => setState(() => _showAll = !_showAll),
                    ),
                  ],
                ),
              ],
              if (listing)
                Padding(
                  padding: EdgeInsets.only(top: sp.xs),
                  child: _DraftTrackList(
                    key: Key('draft-list-$id'),
                    draft: draft,
                  ),
                ),
              SizedBox(height: sp.sm),
              _DraftFooter(
                draft: draft,
                onSave: widget.onSave,
                onDiscard: widget.onDiscard,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The mosaic, then the tag, name, size and description beside it.
class _DraftHeader extends StatelessWidget {
  const _DraftHeader({required this.draft, required this.showTag});

  final DraftCard draft;
  final bool showTag;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final description = draft.description?.trim() ?? '';
    final size = _sizeLabel(draft);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _DraftMosaic(
          key: Key('draft-mosaic-${draft.draftId}'),
          tracks: draft.tracks,
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showTag)
                Padding(
                  padding: EdgeInsets.only(bottom: sp.xxs + 2),
                  child: _NothingSavedTag(
                    key: Key('draft-tag-${draft.draftId}'),
                  ),
                ),
              Semantics(
                header: true,
                child: Text(
                  draft.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.titleMedium.copyWith(color: c.text),
                ),
              ),
              Text(size, style: t.bodySmall.copyWith(color: c.textSecondary)),
              if (description.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(top: sp.xxs),
                  child: Text(
                    description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodySmall.copyWith(color: c.textSecondary),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// "25 songs · 1 h 42 min". The time is the sum of the songs' lengths, and
/// only when the draft carries every song with its length; otherwise just the
/// count.
String _sizeLabel(DraftCard draft) {
  final count = countLabel(draft.count, 'song');
  final tracks = draft.tracks;
  if (tracks.isEmpty || tracks.length != draft.count) return count;
  var seconds = 0;
  for (final track in tracks) {
    final s = track.seconds;
    if (s == null) return count;
    seconds += s;
  }
  return '$count · ${_durationLabel(seconds)}';
}

String _durationLabel(int seconds) {
  final minutes = (seconds / Duration.secondsPerMinute).round().clamp(
    1,
    1 << 30,
  );
  final hours = minutes ~/ Duration.minutesPerHour;
  final rest = minutes % Duration.minutesPerHour;
  if (hours == 0) return '$rest min';
  if (rest == 0) return '$hours h';
  return '$hours h $rest min';
}

/// "Nothing is saved yet": a small accent-tinted tag.
class _NothingSavedTag extends StatelessWidget {
  const _NothingSavedTag({super.key});

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    final accent = context.accent.color;
    final light = Color.lerp(accent, context.colors.white, 0.4)!;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.18),
        borderRadius: TempoTokens.radius.pillAll,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(
          'Nothing is saved yet',
          style: t.chip.copyWith(fontSize: 11, height: 14 / 11, color: light),
        ),
      ),
    );
  }
}

/// Up to four distinct covers in a 2 by 2 square, or one cover when the draft
/// has one. With two or three, the covers repeat so no corner is empty.
class _DraftMosaic extends StatelessWidget {
  const _DraftMosaic({super.key, required this.tracks});

  final List<AssistantCard> tracks;

  @override
  Widget build(BuildContext context) {
    final ids = <int>[];
    for (final track in tracks) {
      if (!ids.contains(track.id)) ids.add(track.id);
      if (ids.length == 4) break;
    }
    final radius = BorderRadius.circular(TempoTokens.radius.thumb);
    if (ids.length < 2) {
      return ClipRRect(
        borderRadius: radius,
        child: ids.isEmpty
            ? const TempoCover(
                url: null,
                size: _mosaicSize,
                radius: BorderRadius.zero,
              )
            : CardCover(trackId: ids.first, size: _mosaicSize, radius: 0),
      );
    }
    const half = _mosaicSize / 2;
    Widget cell(int i) =>
        CardCover(trackId: ids[i % ids.length], size: half, radius: 0);
    return ClipRRect(
      borderRadius: radius,
      child: SizedBox.square(
        dimension: _mosaicSize,
        child: Column(
          children: [
            Row(children: [cell(0), cell(1)]),
            Row(children: [cell(2), cell(3)]),
          ],
        ),
      ),
    );
  }
}

/// Every song in the draft: title and artist, and the length. About six rows
/// show, then it scrolls.
class _DraftTrackList extends StatelessWidget {
  const _DraftTrackList({super.key, required this.draft});

  final DraftCard draft;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        maxHeight: _listRowHeight * _rowsBeforeScroll,
      ),
      child: ListView(
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        children: [
          for (final track in draft.tracks)
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: _listRowHeight),
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: sp.xxs),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.body.copyWith(color: c.text),
                          ),
                          Text(
                            track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.bodySmall.copyWith(color: c.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    if (track.seconds != null) ...[
                      SizedBox(width: sp.sm),
                      Text(
                        clockLabel(Duration(seconds: track.seconds!)),
                        style: t.numeral.copyWith(color: c.textSecondary),
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// What sits under the card: Save and Discard, or how the save went.
class _DraftFooter extends StatelessWidget {
  const _DraftFooter({
    required this.draft,
    required this.onSave,
    required this.onDiscard,
  });

  final DraftCard draft;
  final VoidCallback onSave;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final id = draft.draftId;
    final accent = context.accent.color;
    return switch (draft.status) {
      DraftStatus.pending || DraftStatus.failed => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (draft.status == DraftStatus.failed)
            Padding(
              padding: EdgeInsets.only(bottom: sp.xs),
              child: Text(
                draft.error ?? "Couldn't save the playlist",
                style: t.bodySmall.copyWith(color: c.danger),
              ),
            ),
          CardPill(
            key: Key('draft-save-$id'),
            kind: PillKind.solid,
            expand: true,
            height: TempoTokens.size.buttonHeight,
            label: draft.status == DraftStatus.failed
                ? 'Try again'
                : 'Save playlist',
            onTap: onSave,
          ),
          Align(
            alignment: Alignment.center,
            child: CardPill(
              key: Key('draft-discard-$id'),
              kind: PillKind.quiet,
              label: 'Discard',
              onTap: onDiscard,
            ),
          ),
        ],
      ),
      DraftStatus.saving => Row(
        children: [
          SizedBox.square(
            dimension: TempoTokens.size.iconSmall,
            child: CircularProgressIndicator(
              strokeWidth: TempoTokens.size.spinnerStroke,
            ),
          ),
          SizedBox(width: sp.xs),
          Flexible(
            child: Text(
              'Saving ${draft.added} of ${draft.count}',
              style: t.bodySmall.copyWith(color: c.textSecondary),
            ),
          ),
        ],
      ),
      DraftStatus.saved => Row(
        children: [
          Icon(Icons.check_circle_rounded, color: accent, size: 20),
          SizedBox(width: sp.xs),
          Flexible(
            child: Text(
              'Saved to Playlists',
              style: t.bodySmall.copyWith(color: c.textSecondary),
            ),
          ),
        ],
      ),
      DraftStatus.discarded => Text(
        'Not saved',
        style: t.bodySmall.copyWith(color: c.textSecondary),
      ),
    };
  }
}
