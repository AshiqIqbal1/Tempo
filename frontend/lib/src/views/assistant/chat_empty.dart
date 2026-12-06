import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/chat_header.dart';
import 'package:tempo/src/views/assistant/chat_messages.dart';
import 'package:tempo/src/widgets/cover.dart';

/// The four things to try. They name nobody's music, so they read right in any
/// library.
const _examples = [
  (_Example('Something calm for a long drive', Icons.directions_car_rounded)),
  (_Example('Queue the rest of this album', Icons.queue_music_outlined)),
  (_Example('Make a playlist from my most played', Icons.playlist_add_rounded)),
  (_Example("What's playing?", Icons.graphic_eq_rounded)),
];

class _Example {
  const _Example(this.text, this.icon);

  final String text;
  final IconData icon;
}

// Sizes the board draws that no token has.
const _rowRadius = 16.0;
const _askCover = 44.0;
const _askCoverRadius = 10.0;
const _lockSize = 14.0;

/// What the chat shows before the first message: what the assistant is for, a
/// card to ask about the song that is playing, four things to try and where
/// the question goes. It scrolls on a short phone.
///
/// While the person is dictating ([liveWords] is not null) only the title
/// stays, with the words as they come at the bottom.
class EmptyChat extends ConsumerWidget {
  const EmptyChat({
    super.key,
    required this.provider,
    required this.blocked,
    required this.micNotice,
    required this.liveWords,
    required this.onAsk,
  });

  /// The server's word for who answers (`gemini`), if it has said.
  final String? provider;

  /// Free text cannot be sent now (offline, or no answers left): the rows and
  /// the playing card would only fail.
  final bool blocked;

  /// A microphone notice shows above the box. The page keeps quiet around it.
  final bool micNotice;

  /// What the person is saying, while the microphone is on. Null otherwise.
  final String? liveWords;

  final void Function(String text) onAsk;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final handler = ref.read(audioHandlerProvider);
    final thumbnails = ref.watch(mediaUrlsProvider);
    final dictating = liveWords != null;
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: StreamBuilder<MediaItem?>(
            stream: handler.mediaItem,
            initialData: handler.mediaItem.valueOrNull,
            builder: (context, snap) {
              final song = snap.data;
              return dictating
                  ? _Dictating(words: liveWords!)
                  : _Resting(
                      provider: provider,
                      onAsk: onAsk,
                      askAbout: song != null && !blocked && !micNotice
                          ? _AskAbout(
                              title: song.title,
                              artist: song.artist,
                              coverUrl: thumbnails
                                  .thumbnail(int.tryParse(song.id) ?? 0)
                                  .toString(),
                              accent: readAccentField(song.extras?['accent']),
                            )
                          : null,
                      showExamples: !blocked,
                      showPrivacy: !micNotice,
                    );
            },
          ),
        ),
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title({required this.withLine});

  final bool withLine;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: TempoTokens.space.xxs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'What do you want to hear?',
            style: t.titleLarge.copyWith(color: c.text),
          ),
          if (withLine) ...[
            const SizedBox(height: 6),
            Text(
              'Ask for songs, albums or playlists. I can play them for you.',
              style: t.body.copyWith(color: c.onWashMuted),
            ),
          ],
        ],
      ),
    );
  }
}

/// The page as it waits for a question.
class _Resting extends StatelessWidget {
  const _Resting({
    required this.provider,
    required this.onAsk,
    required this.askAbout,
    required this.showExamples,
    required this.showPrivacy,
  });

  final String? provider;
  final void Function(String text) onAsk;
  final _AskAbout? askAbout;
  final bool showExamples;
  final bool showPrivacy;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    return Padding(
      padding: EdgeInsets.fromLTRB(TempoTokens.size.gutter, 6, 16, sp.xs),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          const _Title(withLine: true),
          if (askAbout case final ask?)
            _AskAboutCard(ask: ask, onTap: () => onAsk(ask.question)),
          if (showExamples) _Examples(onAsk: onAsk),
          if (showPrivacy) _PrivacyLine(provider: provider),
        ],
      ),
    );
  }
}

/// The page while the person talks: the title at the top, the words at the
/// bottom.
class _Dictating extends StatelessWidget {
  const _Dictating({required this.words});

  final String words;

  @override
  Widget build(BuildContext context) {
    const sp = TempoTokens.space;
    final gutter = TempoTokens.size.gutter;
    return Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, sp.lg, gutter, 0),
          child: const _Title(withLine: false),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, sp.md, gutter, sp.sm),
          child: LiveWordsBubble(text: words, listening: true),
        ),
      ],
    );
  }
}

/// The song that is loaded, as the card asks about it.
class _AskAbout {
  const _AskAbout({
    required this.title,
    required this.artist,
    required this.coverUrl,
    required this.accent,
  });

  final String title;
  final String? artist;
  final String coverUrl;
  final String? accent;

  String get question {
    final by = artist?.trim() ?? '';
    return by.isEmpty ? 'Tell me about $title' : 'Tell me about $title by $by';
  }
}

class _AskAboutCard extends StatelessWidget {
  const _AskAboutCard({required this.ask, required this.onTap});

  final _AskAbout ask;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    return Material(
      color: Colors.black.withValues(alpha: 0.22),
      borderRadius: TempoTokens.radius.cardAll,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const Key('assistant-ask-playing'),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(10, 10, 6, 10),
          child: Row(
            spacing: sp.sm,
            children: [
              TempoCover(
                url: ask.coverUrl,
                accent: ask.accent,
                size: _askCover,
                radius: BorderRadius.circular(_askCoverRadius),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Playing now',
                      style: t.bodySmall.copyWith(color: c.onWashMuted),
                    ),
                    Text(
                      'Ask about ${ask.title}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.titleSmall.copyWith(color: c.text),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 22,
                color: c.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Try asking" and four rows, each with an icon in the accent and an arrow.
class _Examples extends StatelessWidget {
  const _Examples({required this.onAsk});

  final void Function(String text) onAsk;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final accent = context.accent.color;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: sp.xs,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(sp.xxs, 0, sp.xxs, 2),
          child: Text(
            'Try asking'.toUpperCase(),
            style: t.label.copyWith(color: c.onWashMuted),
          ),
        ),
        for (var i = 0; i < _examples.length; i++)
          Material(
            color: c.surface1,
            borderRadius: BorderRadius.circular(_rowRadius),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: Key('assistant-example-$i'),
              onTap: () => onAsk(_examples[i].text),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(sp.md, sp.xs, sp.sm, sp.xs),
                  child: Row(
                    spacing: sp.sm,
                    children: [
                      Icon(_examples[i].icon, size: 22, color: accent),
                      Expanded(
                        child: Text(
                          _examples[i].text,
                          style: t.body.copyWith(
                            color: c.text,
                            fontWeight: FontWeight.w500,
                            fontVariations: const [FontVariation('wght', 500)],
                          ),
                        ),
                      ),
                      Icon(
                        Icons.arrow_forward_rounded,
                        size: 20,
                        color: c.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Where the question goes, said plainly under the suggestions.
class _PrivacyLine extends StatelessWidget {
  const _PrivacyLine({required this.provider});

  final String? provider;

  String get _who {
    final word = provider?.trim().toLowerCase() ?? '';
    if (word == 'gemini') return "Google's Gemini";
    return assistantProviderName(provider) ?? 'the model';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const t = TempoTokens.type;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: TempoTokens.space.xxs),
      child: Text.rich(
        TextSpan(
          children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: EdgeInsets.only(right: TempoTokens.space.xxs),
                child: Icon(
                  Icons.lock_outline_rounded,
                  size: _lockSize,
                  color: c.onWashMuted,
                ),
              ),
            ),
            TextSpan(
              text:
                  'Your question goes to $_who through your server. '
                  'Your music and covers never leave it.',
            ),
          ],
        ),
        style: t.bodySmall.copyWith(color: c.onWashMuted),
      ),
    );
  }
}
