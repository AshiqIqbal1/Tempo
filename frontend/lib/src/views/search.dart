import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/handoff.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/data/recent_searches.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/ask_card.dart';
import 'package:tempo/src/widgets/hold_to_talk.dart';
import 'package:tempo/src/widgets/hold_to_talk_session.dart';
import 'package:tempo/src/widgets/recent_searches.dart';
import 'package:tempo/src/widgets/section_header.dart';
import 'package:tempo/src/widgets/state_view.dart';
import 'package:tempo/src/widgets/state_views.dart';
import 'package:tempo/src/widgets/top_result_card.dart';
import 'package:tempo/src/widgets/track_row.dart';
import 'package:tempo/src/widgets/wash.dart';

/// The Search page, as the owner settled it on the layout board: the big
/// title, the white search pill with a microphone, then one of three looks
/// under it.
///
/// * Before you type: the last five searches, with Clear and an arrow that
///   puts the words back in the box.
/// * Results: the best match as a Top result card, then the other songs as
///   rows.
/// * Nothing found: the message, then a card that hands the words to the
///   assistant.
///
/// The whole page sits on the Library's Deeper wash.
class SearchView extends ConsumerStatefulWidget {
  const SearchView({super.key, this.onAsk, this.initialQuery});

  /// Goes to the Assistant tab. Without it the page has no way to hand a
  /// search over, so it shows no Ask card.
  final VoidCallback? onAsk;

  /// Words to fill the field with and search for as soon as the page opens,
  /// such as when the assistant could not find a song.
  final String? initialQuery;

  @override
  ConsumerState<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends ConsumerState<SearchView>
    with WidgetsBindingObserver, HoldToTalkSession<SearchView> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;

  /// The query sent to the server, set once typing pauses. Results are
  /// shown only while it equals the text in the field.
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final start = widget.initialQuery?.trim() ?? '';
    if (start.isNotEmpty) {
      _controller.text = start;
      _query = start;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    _focus.dispose();
    _debounce?.cancel();
    holdDispose();
    super.dispose();
  }

  /// The app leaving the front loses the finger and the microphone.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    holdLifecycle(state);
  }

  void _onQueryChanged(String text) {
    _debounce?.cancel();
    final query = text.trim();
    if (query.isEmpty) {
      setState(() => _query = '');
      return;
    }
    setState(() {});
    _debounce = Timer(const Duration(milliseconds: 150), () {
      if (mounted) setState(() => _query = query);
    });
  }

  /// Puts [words] in the box with the cursor after them. The search runs as
  /// it does for typing, after the short pause.
  void _fill(String words) {
    _controller.value = TextEditingValue(
      text: words,
      selection: TextSelection.collapsed(offset: words.length),
    );
    _onQueryChanged(words);
    _focus.requestFocus();
  }

  /// Puts [words] in the box and searches for them now, with the keyboard
  /// out of the way so the results show over the bar.
  void _searchFor(String words) {
    _controller.value = TextEditingValue(
      text: words,
      selection: TextSelection.collapsed(offset: words.length),
    );
    _debounce?.cancel();
    _focus.unfocus();
    setState(() => _query = words.trim());
  }

  /// A song from the results was chosen: the search that found it is
  /// remembered, and the whole result list becomes the queue from there.
  void _play(List<TrackModel> results, int index) {
    unawaited(ref.read(recentSearchesProvider.notifier).add(_query));
    ref.read(audioHandlerProvider).loadQueue(results, index);
  }

  @override
  TextEditingController get holdText => _controller;

  @override
  FocusNode get holdFocus => _focus;

  @override
  void holdAccept(String words) => _searchFor(words);

  @override
  void holdRestored(String text) => _onQueryChanged(text);

  @override
  void holdNeedsConsent() => widget.onAsk?.call();

  /// Hands the words that found nothing to the assistant and opens it.
  void _askAssistant(String words) {
    ref.read(assistantHandoffProvider.notifier).ask(words);
    widget.onAsk?.call();
  }

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final c = context.colors;
    holdListen();

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: AccentWash.deep(
        child: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(z.gutter, sp.xs, z.gutter, sp.md),
                child: Semantics(
                  header: true,
                  child: Text(
                    'Search',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.displayLarge.copyWith(color: c.text),
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: z.gutter),
                child: _field(context),
              ),
              _noteLine(context),
              SizedBox(height: sp.sm),
              Expanded(child: _body(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _field(BuildContext context) {
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final c = context.colors;
    // The assistant is what hears a voice command, so the microphone comes
    // and goes with it, as the Ask tab does.
    final voice = ref.watch(
      assistantAvailabilityProvider.select((a) => a.visible),
    );
    final typed = _controller.text.isNotEmpty;

    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: z.fieldHeight),
      child: TextField(
        controller: _controller,
        focusNode: _focus,
        // With words already in it the page shows what was found, not a keyboard.
        autofocus: widget.initialQuery == null,
        onChanged: _onQueryChanged,
        style: t.body.copyWith(color: c.onInverseSurface),
        cursorColor: c.onInverseSurface,
        textAlignVertical: TextAlignVertical.center,
        decoration: InputDecoration(
          hintText: 'Search tracks, artists, albums...',
          hintStyle: t.body.copyWith(color: c.textTertiary),
          prefixIcon: Icon(Icons.search_rounded, color: c.onInverseSurface),
          // Once you type, the clear X sits just before the microphone.
          suffixIcon: typed || voice
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (typed)
                      IconButton(
                        tooltip: 'Clear',
                        icon: Icon(Icons.close_rounded, color: c.textTertiary),
                        onPressed: () {
                          _controller.clear();
                          _onQueryChanged('');
                        },
                      ),
                    if (voice)
                      HoldToTalkButton(
                        listening: holdActive,
                        onDown: holdDown,
                        onUp: holdUp,
                        onCancel: holdCancel,
                        onTap: holdTapHint,
                        onToggle: holdToggle,
                      ),
                  ],
                )
              : null,
          filled: true,
          fillColor: c.inverseSurface,
          border: OutlineInputBorder(
            borderRadius: TempoTokens.radius.pillAll,
            borderSide: BorderSide.none,
          ),
          contentPadding: EdgeInsets.symmetric(
            horizontal: sp.md,
            vertical: sp.sm,
          ),
        ),
      ),
    );
  }

  Widget _noteLine(BuildContext context) =>
      HoldNoteLine(note: holdLine, onSettings: holdOpenSettings);

  Widget _body(BuildContext context) {
    // While the microphone is writing in the box, the page keeps showing what
    // it showed: the words are only searched for once they are final.
    final text = holdMic == HoldMic.idle ? _controller.text.trim() : _query;
    if (text.isEmpty) return _beforeTyping(context);

    final search = searchResultsProvider((
      server: ref.watch(currentServerProvider),
      query: _query,
    ));

    // While typing, the field is ahead of the last query sent: show the
    // spinner rather than results for older text.
    final AsyncValue<List<TrackModel>> value = text == _query
        ? ref.watch(search)
        : const AsyncLoading();

    return asyncView(
      value,
      error: (error) => ErrorView(
        title: "Can't search right now",
        error: error,
        onRetry: () => ref.invalidate(search),
      ),
      data: (results) {
        if (results.isEmpty) return _nothingFound(context, text);
        return _results(context, results);
      },
    );
  }

  /// The last searches, or today's short message when there are none yet.
  Widget _beforeTyping(BuildContext context) {
    final recent = ref.watch(recentSearchesProvider);
    if (recent.isEmpty) {
      return const TempoStateView(
        icon: Icons.search_rounded,
        title: 'Search your library',
        body: 'Find songs by title, artist or album.',
      );
    }
    return ListView(
      padding: EdgeInsets.only(bottom: TempoTokens.space.lg),
      children: [
        RecentSearchesList(
          queries: recent,
          onSearch: _searchFor,
          onFill: _fill,
          onClear: () =>
              unawaited(ref.read(recentSearchesProvider.notifier).clear()),
        ),
      ],
    );
  }

  Widget _nothingFound(BuildContext context, String text) {
    final canAsk =
        widget.onAsk != null &&
        ref.watch(assistantAvailabilityProvider.select((a) => a.visible));
    return _NothingFound(
      query: text,
      onAsk: canAsk ? () => _askAssistant(text) : null,
    );
  }

  /// The best match as a card, then the other songs as rows.
  Widget _results(BuildContext context, List<TrackModel> results) {
    const sp = TempoTokens.space;
    final handler = ref.read(audioHandlerProvider);
    final thumbnails = ref.watch(mediaUrlsProvider);
    final others = results.length - 1;
    // Top result title and card, then Songs and its rows when there are more.
    final count = others > 0 ? 3 + others : 2;

    return StreamBuilder<MediaItem?>(
      stream: handler.mediaItem,
      initialData: handler.mediaItem.valueOrNull,
      builder: (context, mediaSnap) {
        final currentId = mediaSnap.data?.id;
        return ListView.builder(
          padding: EdgeInsets.only(bottom: sp.lg),
          itemCount: count,
          itemBuilder: (context, i) {
            if (i == 0) return const SectionHeader(title: 'Top result');
            if (i == 1) {
              final top = results.first;
              return Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: TempoTokens.size.gutter,
                ),
                child: TopResultCard(
                  title: top.title,
                  subtitle: '${top.artist} · ${top.album}',
                  coverUrl: thumbnails.thumbnailFor(top).toString(),
                  coverAccent: top.accent,
                  playing: currentId == top.id.toString(),
                  onTap: () => _play(results, 0),
                ),
              );
            }
            if (i == 2) return const SectionHeader(title: 'Songs');
            final index = i - 2;
            final track = results[index];
            return TrackRow(
              title: track.title,
              subtitle: '${track.artist} · ${track.album}',
              coverUrl: thumbnails.thumbnailFor(track).toString(),
              coverAccent: track.accent,
              playing: currentId == track.id.toString(),
              onTap: () => _play(results, index),
            );
          },
        );
      },
    );
  }
}

/// "No results", then the card that hands the words to the assistant. The
/// card is left out when there is no assistant to hand them to.
class _NothingFound extends StatelessWidget {
  const _NothingFound({required this.query, required this.onAsk});

  final String query;
  final VoidCallback? onAsk;

  // The message sits above the card, so it is a step smaller than a page of
  // its own (the board draws an 88 dp tile with a 40 dp icon).
  static const _tile = 88.0;
  static const _icon = 40.0;
  static const _tileRadius = 24.0;

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final c = context.colors;
    final accent = context.accent.color;
    final ask = onAsk;

    return ListView(
      padding: EdgeInsets.only(top: sp.lg, bottom: sp.lg),
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: sp.xl),
          child: Column(
            children: [
              DecoratedBox(
                key: const Key('state-icon-tile'),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: TempoTokens.wash.tintTile),
                  borderRadius: BorderRadius.circular(_tileRadius),
                ),
                child: SizedBox.square(
                  dimension: _tile,
                  child: Icon(
                    Icons.search_off_rounded,
                    color: accent,
                    size: _icon,
                  ),
                ),
              ),
              SizedBox(height: sp.md + sp.xxs),
              Semantics(
                header: true,
                child: Text(
                  'No results',
                  textAlign: TextAlign.center,
                  style: t.titleLarge.copyWith(color: c.text),
                ),
              ),
              SizedBox(height: sp.xxs),
              Text(
                'Nothing in your library matches "$query".',
                textAlign: TextAlign.center,
                style: t.body.copyWith(color: c.textSecondary),
              ),
            ],
          ),
        ),
        if (ask != null)
          Padding(
            padding: EdgeInsets.fromLTRB(
              TempoTokens.size.gutter,
              sp.lg,
              TempoTokens.size.gutter,
              0,
            ),
            child: AskTempoCard(query: query, onAsk: ask),
          ),
      ],
    );
  }
}
