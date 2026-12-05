import 'package:tempo/src/assistant/events.dart';

/// The commands that run on the phone without the server: they need no model,
/// and they work offline.
enum LocalCommand {
  pause,
  next,
  previous,
  shuffle;

  /// The action the server would send for it, so one executor runs both.
  AssistantAction toAction(String actionId) =>
      ControlAction(actionId, switch (this) {
        LocalCommand.pause => ControlKind.pause,
        LocalCommand.next => ControlKind.next,
        LocalCommand.previous => ControlKind.previous,
        LocalCommand.shuffle => ControlKind.shuffleOn,
      });
}

const _phrases = <String, LocalCommand>{
  'pause': LocalCommand.pause,
  'pause music': LocalCommand.pause,
  'pause the music': LocalCommand.pause,
  'pause song': LocalCommand.pause,
  'pause the song': LocalCommand.pause,
  'next': LocalCommand.next,
  'next song': LocalCommand.next,
  'next track': LocalCommand.next,
  'skip': LocalCommand.next,
  'skip song': LocalCommand.next,
  'skip track': LocalCommand.next,
  'previous': LocalCommand.previous,
  'previous song': LocalCommand.previous,
  'previous track': LocalCommand.previous,
  'go back': LocalCommand.previous,
  'shuffle': LocalCommand.shuffle,
  'shuffle music': LocalCommand.shuffle,
  'shuffle my music': LocalCommand.shuffle,
  'shuffle songs': LocalCommand.shuffle,
};

/// The local command [text] says, or null. Only these exact phrases match,
/// ignoring case and punctuation: anything else goes to the assistant.
LocalCommand? matchLocalCommand(String text) {
  final plain = text
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return _phrases[plain];
}
