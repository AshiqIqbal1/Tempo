import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/models/track.dart';

/// A question another screen wants put in the assistant's message box, such as
/// the one the Queue sheet builds. It waits here, null when there is none,
/// until the chat takes it and clears it. The person still presses send.
final assistantAskProvider = NotifierProvider<AssistantAsk, String?>(
  AssistantAsk.new,
);

class AssistantAsk extends Notifier<String?> {
  @override
  String? build() => null;

  void ask(String prompt) => state = prompt;

  void clear() => state = null;

  // Asking the same thing again must still reach the listeners, so the shell
  // opens the Ask tab again for a prompt that is still waiting.
  @override
  bool updateShouldNotify(String? previous, String? next) => true;
}

/// How many songs of the queue the prompt names.
const _namedSongs = 3;

/// The longest a song title may be in the prompt.
const _titleChars = 40;

/// What the assistant is asked from the Queue sheet: more songs like the ones
/// coming up. Short and plain, well inside the assistant's message limit.
String queueAskPrompt(List<TrackModel> tracks) {
  final titles = tracks
      .map((track) => _tidy(track.title))
      .where((title) => title.isNotEmpty)
      .take(_namedSongs)
      .toList();
  if (titles.isEmpty) return 'Suggest some songs to add to my queue.';
  final named = titles.length == 1
      ? titles.first
      : '${titles.take(titles.length - 1).join(', ')} and ${titles.last}';
  return 'Add more songs that fit my queue. It has $named coming up.';
}

/// A title on one line, cut to [_titleChars] with an ellipsis. It is cut by
/// whole characters, so an emoji or a letter with its marks is never split.
String _tidy(String title) {
  final line = title.trim().replaceAll(RegExp(r'\s+'), ' ');
  final chars = line.characters;
  if (chars.length <= _titleChars) return line;
  return '${chars.take(_titleChars - 1)}…';
}
