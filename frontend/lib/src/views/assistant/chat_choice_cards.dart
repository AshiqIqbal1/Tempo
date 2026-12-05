import 'package:flutter/material.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/views/assistant/chat_cards.dart';

/// "Which one do you mean?": each candidate as a card with its cover, why it
/// may be the one and a Play button, then None of these.
class ChoicesBlockView extends StatelessWidget {
  const ChoicesBlockView({
    super.key,
    required this.block,
    required this.onPlay,
    required this.onNone,
  });

  final ChoicesBlock block;
  final PlayCards onPlay;
  final VoidCallback onNone;

  @override
  Widget build(BuildContext context) {
    // A stand-in: the cards are built by the cards task.
    return const SizedBox.shrink();
  }
}

/// "Not in your library": the nearest matches the library has, with Search all
/// songs and Songs like it.
class MissingBlockView extends StatelessWidget {
  const MissingBlockView({
    super.key,
    required this.block,
    required this.onPlay,
    required this.onSearchAll,
    required this.onSongsLike,
  });

  final MissingBlock block;
  final PlayCards onPlay;
  final void Function(String query) onSearchAll;
  final void Function(String query) onSongsLike;

  @override
  Widget build(BuildContext context) {
    // A stand-in: the cards are built by the cards task.
    return const SizedBox.shrink();
  }
}
