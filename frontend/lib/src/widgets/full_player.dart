import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/services/server_config.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/add_to_playlist.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/format.dart';
import 'package:tempo/src/widgets/queue_view.dart';
import 'package:tempo/src/widgets/wash.dart';
import 'package:tempo/src/widgets/waveform.dart';
import 'package:just_audio/just_audio.dart';

/// How far a screen reader's increase and decrease move the seek bar.
const _seekStep = Duration(seconds: 10);

/// How wide the Ask button is, beside the Up next card.
const _askWidth = 76.0;

/// What the player hands back to whoever opened it, when it closes.
enum PlayerExit {
  /// Ask was tapped: leave the player and open the Assistant.
  ask,
}

/// Now Playing. A bottom sheet over the Library's Deeper wash of the song's
/// accent on the page colour: where the song is playing from, the cover, the
/// title, the waveform (or the plain seek bar until peaks arrive), the
/// controls, and the next song with an Ask button beside it. There is no
/// volume slider: the phone's own buttons set the volume.
class FullPlayer extends ConsumerStatefulWidget {
  const FullPlayer({super.key});

  @override
  ConsumerState<FullPlayer> createState() => _FullPlayerState();
}

class _FullPlayerState extends ConsumerState<FullPlayer> {
  Future<void> _openQueue() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      // On its side the queue takes the whole width for its two columns.
      constraints: context.landscape ? const BoxConstraints() : null,
      builder: (_) => const QueueSheet(),
    );
    // The queue may have changed while it was open.
    if (mounted) setState(() {});
  }

  /// Leaves the player; the shell opens the Assistant, which already knows
  /// what is playing.
  void _ask() => Navigator.of(context).maybePop(PlayerExit.ask);

  @override
  Widget build(BuildContext context) {
    final handler = ref.read(audioHandlerProvider);
    final assistant = ref.watch(
      assistantAvailabilityProvider.select((a) => a.visible),
    );
    final mq = MediaQuery.of(context);
    final landscape = mq.orientation == Orientation.landscape;
    final height = landscape
        ? mq.size.height
        : mq.size.height * TempoTokens.size.playerSheetFraction;

    return Material(
      type: MaterialType.transparency,
      child: ClipRRect(
        borderRadius: landscape
            ? BorderRadius.zero
            : TempoTokens.radius.sheetTop,
        child: SizedBox(
          height: height,
          child: ColoredBox(
            key: const Key('player-page'),
            color: context.colors.bg,
            child: AccentWash.deep(
              child: SafeArea(
                child: StreamBuilder<MediaItem?>(
                  stream: handler.mediaItem,
                  initialData: handler.mediaItem.valueOrNull,
                  builder: (context, snap) => StreamBuilder<bool>(
                    stream: handler.player.shuffleModeEnabledStream,
                    initialData: handler.player.shuffleModeEnabled,
                    builder: (context, shuffleSnap) => StreamBuilder<LoopMode>(
                      stream: handler.player.loopModeStream,
                      builder: (context, loopSnap) {
                        final loop = loopSnap.data ?? LoopMode.off;
                        // What the player will actually play next: shuffle
                        // changes the order, repeat one replays this song and
                        // repeat all wraps back to the start.
                        final next = handler.nextEntry(loop)?.track;
                        final body = _Body(
                          handler: handler,
                          item: snap.data,
                          next: next,
                          shuffle: shuffleSnap.data ?? false,
                          repeatOne: loop == LoopMode.one,
                          onOpenQueue: _openQueue,
                          onAsk: assistant ? _ask : null,
                        );
                        return landscape
                            ? _Landscape(body: body)
                            : _Portrait(body: body);
                      },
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

/// What the player shows, split into the pieces both orientations lay out.
class _Body {
  const _Body({
    required this.handler,
    required this.item,
    required this.next,
    required this.shuffle,
    required this.repeatOne,
    required this.onOpenQueue,
    required this.onAsk,
  });

  final TempoAudioHandler handler;
  final MediaItem? item;
  final TrackModel? next;
  final bool shuffle;
  final bool repeatOne;
  final VoidCallback onOpenQueue;

  /// Null when the Assistant is not available, and the Ask button is left out.
  final VoidCallback? onAsk;

  Widget cover(double side) {
    final art =
        (item?.extras?['artUrl'] as String?) ?? item?.artUri?.toString();
    return SizedBox.square(
      key: const Key('player-cover'),
      dimension: side,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: TempoTokens.radius.heroAll,
          boxShadow: TempoTokens.shadow.coverLarge,
        ),
        child: TempoCover(
          url: art,
          accent: readAccentField(item?.extras?['accent']),
          size: side,
          radius: TempoTokens.radius.heroAll,
        ),
      ),
    );
  }

  Widget topBar() => _TopBar(handler: handler, album: item?.album);

  Widget info() => _Info(item: item);

  Widget seek() => _SeekBar(handler: handler);

  Widget controls({bool compact = false}) =>
      _Controls(handler: handler, compact: compact);

  /// The next song, or the queue button when nothing is left, with the Ask
  /// button beside it when the Assistant is there.
  Widget footer() {
    final ask = onAsk;
    final gap = TempoTokens.space.xs;
    final next = this.next;
    if (next == null) {
      final queue = Center(
        child: IconButton(
          tooltip: 'Queue',
          iconSize: TempoTokens.size.icon,
          icon: Icon(
            Icons.queue_music_rounded,
            color: TempoTokens.colors.textSecondary,
          ),
          onPressed: onOpenQueue,
        ),
      );
      if (ask == null) return queue;
      return Row(
        children: [
          Expanded(child: queue),
          SizedBox(width: gap),
          _AskButton(onTap: ask),
        ],
      );
    }
    final up = _UpNext(
      track: next,
      shuffle: shuffle,
      repeatOne: repeatOne,
      onTap: onOpenQueue,
    );
    if (ask == null) return up;
    // The button is as tall as the card, without asking the card how tall it
    // is: the cover inside it cannot answer that.
    return Stack(
      children: [
        Padding(
          padding: EdgeInsetsDirectional.only(end: _askWidth + gap),
          child: up,
        ),
        PositionedDirectional(
          top: 0,
          bottom: 0,
          end: 0,
          child: _AskButton(onTap: ask),
        ),
      ],
    );
  }
}

class _Portrait extends StatelessWidget {
  const _Portrait({required this.body});

  final _Body body;

  @override
  Widget build(BuildContext context) {
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    return LayoutBuilder(
      builder: (context, box) {
        final width = math.min(box.maxWidth, z.maxContentWidth);
        final available = width - 2 * z.gutter;
        final cover = body.next == null
            ? available
            : available - z.playerCoverShrink;
        return SingleChildScrollView(
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: z.maxContentWidth,
                minHeight: box.maxHeight,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: z.gutter),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        body.topBar(),
                        SizedBox(height: sp.sm),
                        Center(child: body.cover(cover)),
                      ],
                    ),
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: sp.md),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          body.info(),
                          SizedBox(height: sp.md),
                          body.seek(),
                          SizedBox(height: sp.xs),
                          body.controls(),
                        ],
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.only(bottom: sp.md),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [body.footer()],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The phone on its side: the portrait groups set side by side. The top bar
/// and the cover on the left, the song, the seek bar, the controls and the
/// next song on the right, so the short screen needs no scrolling.
class _Landscape extends StatelessWidget {
  const _Landscape({required this.body});

  final _Body body;

  @override
  Widget build(BuildContext context) {
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: z.gutter, vertical: sp.xs),
      child: LayoutBuilder(
        builder: (context, box) {
          // The cover fills what the top bar leaves of the height; a large
          // font makes the top bar taller and the cover smaller.
          final width = math.max(
            0.0,
            math.min(box.maxHeight - z.minTouch - sp.xs, box.maxWidth * 0.4),
          );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: width,
                child: Column(
                  children: [
                    body.topBar(),
                    SizedBox(height: sp.xs),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, left) => Align(
                          alignment: Alignment.topCenter,
                          child: body.cover(
                            math.min(left.maxWidth, left.maxHeight),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: sp.lg),
              Expanded(
                // Scrolls only when a large font makes it taller than the
                // screen.
                child: SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: box.maxHeight),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            body.info(),
                            SizedBox(height: sp.xs),
                            body.seek(),
                            body.controls(compact: true),
                          ],
                        ),
                        Padding(
                          padding: EdgeInsets.only(top: sp.xs),
                          child: body.footer(),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Close on the left, where the song is playing from in the middle, Add to
/// playlist on the right. The app does not record which playlist or search a
/// queue came from, so "from" is the album the song is on. With no album to
/// name, the middle says what it always did.
class _TopBar extends StatelessWidget {
  const _TopBar({required this.handler, required this.album});

  final TempoAudioHandler handler;
  final String? album;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    final track = handler.currentTrack;
    final from = album;
    final label = Text(
      from == null || from.isEmpty ? 'NOW PLAYING' : 'PLAYING FROM',
      textAlign: TextAlign.center,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: t.label.copyWith(color: c.onWashMuted),
    );
    return Row(
      children: [
        IconButton(
          tooltip: 'Close player',
          iconSize: TempoTokens.size.iconMedium,
          icon: Icon(Icons.keyboard_arrow_down_rounded, color: c.text),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        Expanded(
          child: from == null || from.isEmpty
              ? label
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    label,
                    Text(
                      from,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.titleSmall.copyWith(color: c.text),
                    ),
                  ],
                ),
        ),
        IconButton(
          tooltip: 'Add to playlist',
          iconSize: TempoTokens.size.icon,
          icon: Icon(Icons.playlist_add_rounded, color: c.text),
          onPressed: track == null
              ? null
              : () => showAddToPlaylistDialog(context, track),
        ),
      ],
    );
  }
}

class _Info extends StatelessWidget {
  const _Info({required this.item});

  final MediaItem? item;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    final album = item?.album;
    final line = [
      item?.artist ?? '',
      if (album != null && album.isNotEmpty) album,
    ].where((s) => s.isNotEmpty).join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          item?.title ?? '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.titleLarge.copyWith(color: c.text),
        ),
        SizedBox(height: TempoTokens.space.xxs),
        Text(
          line,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.body.copyWith(color: c.onWash),
        ),
      ],
    );
  }
}

/// The progress control. With the track's peaks it is the waveform: bars
/// before the position in the accent, the rest faint. Without peaks (still
/// being analysed, failed, or no ffmpeg on the server) it is the plain seek
/// bar. Tap or drag to seek either way.
class _SeekBar extends ConsumerWidget {
  const _SeekBar({required this.handler});

  final TempoAudioHandler handler;

  Duration _total() {
    final playerDuration = handler.player.duration;
    if (playerDuration != null && playerDuration > Duration.zero) {
      return playerDuration;
    }
    return handler.mediaItem.valueOrNull?.duration ?? Duration.zero;
  }

  Duration _clamp(Duration d, Duration total) {
    if (d < Duration.zero) return Duration.zero;
    return d > total ? total : d;
  }

  void _seekTo(double fraction, Duration total) {
    if (total <= Duration.zero) return;
    final f = fraction.clamp(0.0, 1.0);
    handler.seek(Duration(milliseconds: (f * total.inMilliseconds).round()));
  }

  /// The peaks of the playing track, or null while there are none.
  List<int>? _peaks(WidgetRef ref) {
    final server = ref.watch(serverUrlProvider);
    final trackId = int.tryParse(handler.mediaItem.valueOrNull?.id ?? '');
    if (server == null || trackId == null) return null;
    return ref
        .watch(trackWaveformProvider((server: server, trackId: trackId)))
        .valueOrNull
        ?.peaks;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final accent = context.accent.color;
    final numerals = TempoTokens.type.numeral.copyWith(color: c.onWashMuted);
    final peaks = _peaks(ref);

    return StreamBuilder<Duration>(
      stream: handler.player.positionStream,
      builder: (context, snap) {
        final total = _total();
        var position = snap.data ?? Duration.zero;
        if (total > Duration.zero && position > total) position = total;
        final progress = total > Duration.zero
            ? position.inMilliseconds / total.inMilliseconds
            : 0.0;
        final fraction = progress.clamp(0.0, 1.0);
        final remaining = total > position ? total - position : Duration.zero;

        return Column(
          children: [
            Semantics(
              key: const Key('seek-bar'),
              container: true,
              label: 'Seek',
              value: '${clockLabel(position)} of ${clockLabel(total)}',
              increasedValue: clockLabel(_clamp(position + _seekStep, total)),
              decreasedValue: clockLabel(_clamp(position - _seekStep, total)),
              onIncrease: () => _seekTo(
                (position + _seekStep).inMilliseconds /
                    math.max(total.inMilliseconds, 1),
                total,
              ),
              onDecrease: () => _seekTo(
                (position - _seekStep).inMilliseconds /
                    math.max(total.inMilliseconds, 1),
                total,
              ),
              child: LayoutBuilder(
                builder: (context, box) {
                  final width = box.maxWidth;
                  double fractionAt(double dx) => width <= 0 ? 0 : dx / width;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (d) =>
                        _seekTo(fractionAt(d.localPosition.dx), total),
                    onHorizontalDragUpdate: (d) =>
                        _seekTo(fractionAt(d.localPosition.dx), total),
                    child: peaks != null
                        ? SizedBox(
                            key: const Key('waveform-box'),
                            height: kWaveformHeight,
                            child: WaveformView(
                              peaks: peaks,
                              progress: fraction,
                              played: accent,
                              unplayed: c.white.withValues(alpha: 0.28),
                            ),
                          )
                        : _plainSeekTrack(
                            c: c,
                            accent: accent,
                            fraction: fraction,
                            width: width,
                          ),
                  );
                },
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(clockLabel(position), style: numerals),
                Text('-${clockLabel(remaining)}', style: numerals),
              ],
            ),
          ],
        );
      },
    );
  }

  /// The plain bar: a track, the accent filled to [fraction], and a thumb.
  Widget _plainSeekTrack({
    required TempoColors c,
    required Color accent,
    required double fraction,
    required double width,
  }) {
    const z = TempoTokens.size;
    return SizedBox(
      height: z.minTouch,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          SizedBox(
            key: const Key('seek-track'),
            height: z.seekTrack,
            child: ClipRRect(
              borderRadius: TempoTokens.radius.pillAll,
              child: DecoratedBox(
                decoration: BoxDecoration(color: c.outline),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FractionallySizedBox(
                    widthFactor: fraction,
                    child: DecoratedBox(
                      key: const Key('seek-fill'),
                      decoration: BoxDecoration(color: accent),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: width * fraction - z.seekThumb / 2,
            child: SizedBox.square(
              key: const Key('seek-thumb'),
              dimension: z.seekThumb,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: c.white,
                  shape: BoxShape.circle,
                  boxShadow: TempoTokens.shadow.cover,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({required this.handler, this.compact = false});

  final TempoAudioHandler handler;

  /// A smaller play button, for the short landscape screen.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const z = TempoTokens.size;
    final accent = context.accent;

    return StreamBuilder<PlaybackState>(
      stream: handler.playbackState,
      initialData: handler.playbackState.valueOrNull,
      builder: (context, snapshot) {
        final playing = snapshot.data?.playing ?? false;
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            StreamBuilder<bool>(
              stream: handler.player.shuffleModeEnabledStream,
              builder: (context, snap) {
                final on = snap.data ?? false;
                return IconButton(
                  tooltip: 'Shuffle',
                  iconSize: z.icon,
                  onPressed: handler.toggleShuffle,
                  icon: Icon(
                    Icons.shuffle_rounded,
                    color: on ? accent.color : c.textSecondary,
                  ),
                );
              },
            ),
            IconButton(
              tooltip: 'Previous',
              iconSize: z.iconLarge,
              padding: EdgeInsets.all(TempoTokens.space.xxs),
              onPressed: handler.skipToPrevious,
              icon: Icon(Icons.skip_previous_rounded, color: c.text),
            ),
            _PlayButton(
              playing: playing,
              compact: compact,
              onPressed: playing ? handler.pause : handler.play,
            ),
            IconButton(
              tooltip: 'Next',
              iconSize: z.iconLarge,
              padding: EdgeInsets.all(TempoTokens.space.xxs),
              onPressed: handler.skipToNext,
              icon: Icon(Icons.skip_next_rounded, color: c.text),
            ),
            StreamBuilder<LoopMode>(
              stream: handler.player.loopModeStream,
              builder: (context, snap) {
                final mode = snap.data ?? LoopMode.off;
                return IconButton(
                  tooltip: 'Repeat',
                  iconSize: z.icon,
                  onPressed: handler.cycleLoopMode,
                  icon: Icon(
                    mode == LoopMode.one
                        ? Icons.repeat_one_rounded
                        : Icons.repeat_rounded,
                    color: mode == LoopMode.off
                        ? c.textSecondary
                        : accent.color,
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({
    required this.playing,
    required this.onPressed,
    this.compact = false,
  });

  final bool playing;
  final VoidCallback onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final accent = context.accent;
    return Semantics(
      button: true,
      label: playing ? 'Pause' : 'Play',
      excludeSemantics: true,
      onTap: onPressed,
      child: SizedBox.square(
        key: const Key('play-button'),
        dimension: compact
            ? TempoTokens.size.playButtonCompact
            : TempoTokens.size.playButton,
        child: Material(
          color: accent.color,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Center(
              child: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: accent.onColor,
                size: compact
                    ? TempoTokens.size.iconLarge
                    : TempoTokens.size.iconPlay,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// E3: the song that plays after this one. Tap it for the queue.
class _UpNext extends ConsumerWidget {
  const _UpNext({
    required this.track,
    required this.shuffle,
    required this.repeatOne,
    required this.onTap,
  });

  final TrackModel track;
  final bool shuffle;
  final bool repeatOne;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final thumbnails = ref.watch(mediaUrlsProvider);

    final label = repeatOne
        ? 'UP NEXT · REPEAT ONE'
        : shuffle
        ? 'UP NEXT · SHUFFLE ON'
        : 'UP NEXT';
    return Semantics(
      button: true,
      label: 'Up next: ${track.title}, ${track.artist}. Open the queue.',
      excludeSemantics: true,
      onTap: onTap,
      child: DecoratedBox(
        key: const Key('up-next-card'),
        decoration: BoxDecoration(
          color: c.surface1,
          borderRadius: TempoTokens.radius.cardAll,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: TempoTokens.radius.cardAll,
            onTap: onTap,
            child: Padding(
              padding: EdgeInsets.all(sp.sm),
              child: Row(
                children: [
                  TempoCover(
                    url: thumbnails.thumbnailFor(track).toString(),
                    accent: track.accent,
                    size: TempoTokens.size.upNextCover,
                  ),
                  SizedBox(width: sp.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.caption.copyWith(color: c.textSecondary),
                        ),
                        Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.titleSmall.copyWith(color: c.text),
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
                  Icon(
                    Icons.queue_music_rounded,
                    color: c.textSecondary,
                    size: TempoTokens.size.icon,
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

/// Ask, beside the Up next card: a card of its own with a sparkle in the
/// accent and the word under it. It leaves the player for the Assistant.
class _AskButton extends StatelessWidget {
  const _AskButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accent = context.accent;
    return Semantics(
      button: true,
      label: 'Ask about this song',
      excludeSemantics: true,
      onTap: onTap,
      child: SizedBox(
        key: const Key('ask-button'),
        width: _askWidth,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: c.surface1,
            borderRadius: TempoTokens.radius.cardAll,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: TempoTokens.radius.cardAll,
              onTap: onTap,
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: TempoTokens.space.sm),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      color: accent.color,
                      size: 26,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Ask',
                      maxLines: 1,
                      style: TempoTokens.type.chip.copyWith(color: c.text),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
