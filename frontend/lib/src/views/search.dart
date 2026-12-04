import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/data/providers.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/state_view.dart';
import 'package:frontend/src/widgets/state_views.dart';
import 'package:frontend/src/widgets/track_row.dart';

class SearchView extends ConsumerStatefulWidget {
  const SearchView({super.key});

  @override
  ConsumerState<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends ConsumerState<SearchView> {
  final _controller = TextEditingController();
  Timer? _debounce;

  /// The query sent to the server, set once typing pauses. Results are
  /// shown only while it equals the text in the field.
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    _debounce?.cancel();
    super.dispose();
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

  @override
  Widget build(BuildContext context) {
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final c = context.colors;

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: SafeArea(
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
            SizedBox(height: sp.sm),
            Expanded(child: _body(context)),
          ],
        ),
      ),
    );
  }

  Widget _field(BuildContext context) {
    const t = TempoTokens.type;
    const z = TempoTokens.size;
    const sp = TempoTokens.space;
    final c = context.colors;

    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: z.fieldHeight),
      child: TextField(
        controller: _controller,
        autofocus: true,
        onChanged: _onQueryChanged,
        style: t.body.copyWith(color: c.onInverseSurface),
        cursorColor: c.onInverseSurface,
        textAlignVertical: TextAlignVertical.center,
        decoration: InputDecoration(
          hintText: 'Search tracks, artists, albums...',
          hintStyle: t.body.copyWith(color: c.textTertiary),
          prefixIcon: Icon(Icons.search_rounded, color: c.onInverseSurface),
          suffixIcon: _controller.text.isNotEmpty
              ? IconButton(
                  tooltip: 'Clear',
                  icon: Icon(Icons.close_rounded, color: c.textTertiary),
                  onPressed: () {
                    _controller.clear();
                    _onQueryChanged('');
                  },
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

  Widget _body(BuildContext context) {
    const sp = TempoTokens.space;
    final handler = ref.read(audioHandlerProvider);
    final text = _controller.text.trim();
    final search = searchResultsProvider((
      server: ref.watch(currentServerProvider),
      query: _query,
    ));

    if (text.isEmpty) {
      return const TempoStateView(
        icon: Icons.search_rounded,
        title: 'Search your library',
        body: 'Find songs by title, artist or album.',
      );
    }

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
        if (results.isEmpty) {
          return TempoStateView(
            icon: Icons.search_off_rounded,
            title: 'No results',
            body: 'Nothing in your library matches "$text".',
          );
        }
        final thumbnails = ref.watch(mediaUrlsProvider);
        return StreamBuilder<MediaItem?>(
          stream: handler.mediaItem,
          initialData: handler.mediaItem.valueOrNull,
          builder: (context, mediaSnap) {
            final currentId = mediaSnap.data?.id;
            return ListView.builder(
              padding: EdgeInsets.only(bottom: sp.lg),
              itemCount: results.length,
              itemBuilder: (context, index) {
                final track = results[index];
                return TrackRow(
                  title: track.title,
                  subtitle: '${track.artist} · ${track.album}',
                  coverUrl: thumbnails.thumbnail(track.id).toString(),
                  coverAccent: track.accent,
                  playing: currentId == track.id.toString(),
                  onTap: () => handler.loadQueue(results, index),
                );
              },
            );
          },
        );
      },
    );
  }
}
