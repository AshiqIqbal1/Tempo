import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/consent.dart';
import 'package:tempo/src/assistant/dictation.dart';
import 'package:tempo/src/assistant/handoff.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/data/recent_searches.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/ask_card.dart';
import 'package:tempo/src/widgets/hold_to_talk.dart';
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

/// Where the microphone is, from a finger coming down to the words landing in
/// the box.
enum _Mic {
  idle,

  /// Held long enough to be a hold; the permission and the recognizer are
  /// being checked.
  starting,
  listening,

  /// Let go; the recognizer has a moment to deliver its last words.
  finishing,
}

/// What the line under the box says.
class _Note {
  const _Note(this.text, this.icon, {this.settings = false});

  final String text;
  final IconData icon;

  /// Offers Open settings.
  final bool settings;
}

class _SearchViewState extends ConsumerState<SearchView>
    with WidgetsBindingObserver {
  /// A press shorter than this is a tap, which only gives the hint.
  static const _holdAfter = Duration(milliseconds: 250);
  static const _noteFor = Duration(seconds: 3);

  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;

  _Mic _mic = _Mic.idle;
  Timer? _armTimer;
  Timer? _noteTimer;
  _Note? _note;

  /// A finger is on the microphone.
  bool _pressed = false;

  /// A screen reader started this listen, so only it stops it.
  bool _latched = false;

  /// What the box said before the microphone changed it.
  String _before = '';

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
    _armTimer?.cancel();
    _noteTimer?.cancel();
    super.dispose();
  }

  /// The app leaving the front loses the finger and the microphone.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    _pressed = false;
    _discard();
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

  Dictation get _dictation => ref.read(dictationControllerProvider.notifier);

  // ---- hold to talk ----

  void _micDown() {
    if (!mounted || _latched) return;
    _pressed = true;
    _noteTimer?.cancel();
    setState(() => _note = null);
    // A second hold right after the first: the first words are taken as they
    // stand, and the recognizer is free again.
    if (_mic == _Mic.finishing) _settleNow();
    _armTimer?.cancel();
    _armTimer = Timer(_holdAfter, () {
      _armTimer = null;
      if (mounted && _pressed) _begin();
    });
  }

  void _micUp() {
    if (!mounted || _latched) return;
    _pressed = false;
    final tap = _armTimer?.isActive ?? false;
    _armTimer?.cancel();
    _armTimer = null;
    if (tap) {
      _say(const _Note('Hold to talk', Icons.mic_none_rounded));
    } else {
      _release();
    }
  }

  /// The system took the touch: stop and throw away what was heard.
  void _micCancel() {
    if (!mounted || _latched) return;
    _pressed = false;
    _discard();
  }

  /// A screen reader's way to start and stop, with no finger to hold.
  void _toggle() {
    switch (_mic) {
      case _Mic.idle:
        _armTimer?.cancel();
        _armTimer = null;
        _begin(latch: true);
      case _Mic.starting:
        _discard();
      case _Mic.listening:
        _latched = false;
        _release();
      case _Mic.finishing:
        break;
    }
  }

  void _tapHint() {
    if (_mic == _Mic.idle) {
      _say(const _Note('Hold to talk', Icons.mic_none_rounded));
    }
  }

  /// Starts listening. Until the person has agreed to what the assistant
  /// sends, it opens the Assistant tab, which asks first.
  void _begin({bool latch = false}) {
    if (_mic != _Mic.idle) return;
    final consent = ref.read(assistantConsentProvider).phase;
    if (consent != ConsentPhase.accepted) {
      widget.onAsk?.call();
      return;
    }
    _dictation.clear();
    _latched = latch;
    _before = _controller.text;
    _focus.unfocus();
    setState(() {
      _mic = _Mic.starting;
      _note = null;
    });
    unawaited(_dictation.begin());
  }

  /// The finger lifted: stop listening and take the words the recognizer ends
  /// with.
  void _release() {
    switch (_mic) {
      case _Mic.idle || _Mic.finishing:
        return;
      case _Mic.starting:
        // Let go before the microphone was on: nothing was heard.
        _discard();
        _say(const _Note('Hold to talk', Icons.mic_none_rounded));
      case _Mic.listening:
        setState(() => _mic = _Mic.finishing);
        unawaited(_dictation.finish());
    }
  }

  /// Takes what is heard so far as the words, and frees the recognizer.
  void _settleNow() {
    final words = ref.read(dictationControllerProvider).text.trim();
    _mic = _Mic.idle;
    _latched = false;
    _dictation.clear();
    if (words.isEmpty) {
      _restore();
    } else {
      _searchFor(words);
    }
  }

  /// Stops listening and puts the box back as it was.
  void _discard() {
    _armTimer?.cancel();
    _armTimer = null;
    if (_mic == _Mic.idle) return;
    _mic = _Mic.idle;
    _latched = false;
    _dictation.clear();
    _restore();
    if (mounted) setState(() {});
  }

  void _restore() {
    if (_controller.text == _before) return;
    _controller.value = TextEditingValue(
      text: _before,
      selection: TextSelection.collapsed(offset: _before.length),
    );
    _onQueryChanged(_before);
  }

  /// The recognizer's words, as they come in while the finger is down.
  void _onDictation(DictationState? prev, DictationState next) {
    if (_mic == _Mic.idle) return;
    if (next.listening) {
      if (_mic == _Mic.starting) {
        if (!_pressed && !_latched) {
          // The touch went while the microphone was starting up, such as to
          // the phone's permission prompt.
          _discard();
          return;
        }
        setState(() => _mic = _Mic.listening);
      }
      final words = next.text;
      if (words.isNotEmpty && words != _controller.text) {
        _controller.value = TextEditingValue(
          text: words,
          selection: TextSelection.collapsed(offset: words.length),
        );
        setState(() {});
      }
      return;
    }
    if (prev?.listening ?? false) {
      _ended(next);
    } else if (_mic == _Mic.starting && next.notice != null) {
      _failed(next);
    }
  }

  /// Listening is over. The words are searched for at once; with none, or
  /// with a failure, the box is as it was and the line says why.
  void _ended(DictationState result) {
    final words = result.text.trim();
    _mic = _Mic.idle;
    _latched = false;
    scheduleMicrotask(() {
      if (mounted) _dictation.clear();
    });
    if (result.notice != null && !result.heardNothing) {
      _failed(result);
    } else if (result.heardNothing || words.isEmpty) {
      _restore();
      _say(
        const _Note(
          "I didn't hear anything. Hold to talk and try again.",
          Icons.mic_off_rounded,
        ),
      );
    } else {
      _searchFor(words);
    }
  }

  /// The microphone could not listen, or stopped: the box is as it was.
  void _failed(DictationState result) {
    _mic = _Mic.idle;
    _latched = false;
    _restore();
    final off = result.notice == 'Microphone is off';
    _say(
      _Note(
        off ? 'Microphone is off.' : result.notice!,
        Icons.mic_off_rounded,
        settings: off && result.canOpenSettings,
      ),
      keep: off && result.canOpenSettings,
    );
  }

  /// Shows [note] under the box. One with a way to settings stays until the
  /// next press; the others go by themselves.
  void _say(_Note note, {bool keep = false}) {
    _noteTimer?.cancel();
    setState(() => _note = note);
    if (keep) return;
    _noteTimer = Timer(_noteFor, () {
      if (mounted) setState(() => _note = null);
    });
  }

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
    ref.listen<DictationState>(dictationControllerProvider, _onDictation);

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
                        listening:
                            _mic == _Mic.starting || _mic == _Mic.listening,
                        onDown: _micDown,
                        onUp: _micUp,
                        onCancel: _micCancel,
                        onTap: _tapHint,
                        onToggle: _toggle,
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

  /// "Listening..." while the microphone is on, or the last thing it had to
  /// say. It opens and closes smoothly so the page does not jump.
  Widget _noteLine(BuildContext context) {
    final note = _mic == _Mic.listening
        ? const _Note('Listening...', Icons.mic_rounded)
        : _mic == _Mic.idle
        ? _note
        : null;
    return AnimatedSize(
      duration: context.motion(const Duration(milliseconds: 150)),
      alignment: Alignment.topCenter,
      child: note == null
          ? const SizedBox(width: double.infinity)
          : HoldNote(
              text: note.text,
              icon: note.icon,
              onSettings: note.settings
                  ? () => unawaited(_dictation.openSettings())
                  : null,
            ),
    );
  }

  Widget _body(BuildContext context) {
    // While the microphone is writing in the box, the page keeps showing what
    // it showed: the words are only searched for once they are final.
    final text = _mic == _Mic.idle ? _controller.text.trim() : _query;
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
