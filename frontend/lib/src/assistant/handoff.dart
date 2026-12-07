import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/chat_controller.dart';

/// A first message waiting for the assistant, such as the words of a search
/// that found nothing. It is held here, not passed to the page, because the
/// assistant may not be ready when it is asked: the consent screen can be
/// showing first, and the page may not have been built yet.
final assistantHandoffProvider = NotifierProvider<AssistantHandoff, String?>(
  AssistantHandoff.new,
);

class AssistantHandoff extends Notifier<String?> {
  @override
  String? build() => null;

  /// Holds [text] to be sent. Blank text is ignored, and a later ask replaces
  /// an earlier one that was not taken yet.
  void ask(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    state = trimmed;
  }

  /// The held text, which is then cleared so it is only ever sent once.
  /// Null when nothing is waiting.
  String? take() {
    final text = state;
    if (text == null) return null;
    state = null;
    return text;
  }
}

/// Shows [child] and sends the held prompt to the chat once it is in the tree.
///
/// Put it around the chat only, so a prompt waits through anything shown
/// before the chat (the consent screen). A prompt held before this was built
/// is sent in the first frame; one that arrives later is sent as it comes. If
/// a reply is still coming, the prompt waits for it to end, because the chat
/// takes one turn at a time and would turn the message away.
class AskHandoff extends ConsumerStatefulWidget {
  const AskHandoff({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AskHandoff> createState() => _AskHandoffState();
}

class _AskHandoffState extends ConsumerState<AskHandoff> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _send());
  }

  /// Sends the held prompt, if there is one and the chat can take it.
  void _send() {
    if (!mounted) return;
    if (ref.read(chatControllerProvider).busy) return;
    final text = ref.read(assistantHandoffProvider.notifier).take();
    if (text == null) return;
    unawaited(ref.read(chatControllerProvider.notifier).send(text));
  }

  /// Sends after the change that called for it is done, so the chat is not
  /// changed again from inside its own update.
  void _soon() => scheduleMicrotask(_send);

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(assistantHandoffProvider, (_, next) {
      if (next != null) _soon();
    });
    // A prompt that had to wait for a reply goes when the reply ends.
    ref.listen<bool>(chatControllerProvider.select((chat) => chat.busy), (
      _,
      busy,
    ) {
      if (!busy) _soon();
    });
    return widget.child;
  }
}
