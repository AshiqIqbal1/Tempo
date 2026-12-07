import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/models/track.dart';

/// A run of text in the words under the orb.
class VoiceSpan {
  const VoiceSpan(this.text, {this.bold = false});

  final String text;
  final bool bold;

  @override
  bool operator ==(Object other) =>
      other is VoiceSpan && other.text == text && other.bold == bold;

  @override
  int get hashCode => Object.hash(text, bold);

  @override
  String toString() => bold ? '**$text**' : text;
}

/// What the voice mode page says in each state, as the original board draws
/// it: one main line, an optional sub line, and the hint at the bottom.
///
/// It is plain data, so every state can be checked without a screen.
class VoiceWords {
  const VoiceWords({
    required this.phase,
    required this.hint,
    this.hearing = false,
    this.dim = false,
    this.headline,
    this.reply,
    this.transcript,
    this.sub,
    this.dots = false,
    this.upFirst,
    this.openSettings = false,
    this.waiting = false,
  });

  /// The orb's look. [OrbPhase.paused] with [dim] is the board's "idle dim"
  /// (microphone off, or a turn that failed).
  final OrbPhase phase;
  final bool hearing;
  final bool dim;

  /// The main line in the board's `.h` style: Space Grotesk 600, 25/30.
  final String? headline;

  /// The reply in the `.h.sm` style: Inter 500, 19/27.
  final List<VoiceSpan>? reply;

  /// What is being said, live: the sentence so far and the unfinished word,
  /// which is grey and followed by a caret.
  final ({String done, String tail})? transcript;

  /// The `.s` line: Inter 400, 15/22, grey.
  final String? sub;

  /// Three dots after [sub], while the assistant works.
  final bool dots;

  /// The song that is about to play, for the Up first row.
  final TrackModel? upFirst;

  /// The filled Open settings pill, the one button of voice mode.
  final bool openSettings;

  /// The orb waits for "hey Tempo" (and not for a tap alone).
  final bool waiting;

  /// The line at the bottom of the page.
  final String hint;
}

const _swipe = 'Swipe down to go back to the chat.';
const _orSwipe = 'Or swipe down to go back to the chat.';
const _listeningAgain = 'Listening. Say what you want next.';

/// The sentence that gives an idea of what to say.
const voiceTry = 'Try: "something mellow for the evening"';

/// The main line while the assistant works, for the tool it is using.
String thinkingHeadline(String? tool) => switch (tool) {
  'search_library' || 'get_album' || 'list_facets' => 'Looking in your library',
  'get_listening_history' => 'Looking at what you play',
  'get_now_playing' => 'Checking what is playing',
  'play' || 'control_playback' => 'Getting the music ready',
  'propose_playlist' => 'Putting a playlist together',
  _ => 'Thinking',
};

/// The words for [v].
///
/// [captions] is the setting that shows the words under the orb. When it is
/// off, what the person said and what the assistant said stay out; the lines
/// that say what state the orb is in stay, since without them a page that
/// cannot listen would say nothing. Little of a reply is said aloud (only
/// "Playing" and a song's title), so the reply is shown as it arrives and
/// stays until the person speaks again.
VoiceWords voiceWords(VoiceState v, {required bool captions}) {
  final orb = v.orb;

  // Voice mode is still checking the microphone. It opens as listening, as
  // the board does, and drops to the mic off look if it cannot listen.
  if (v.opening && orb.phase == OrbPhase.paused) {
    return _listening(v, captions: captions, hearing: false);
  }

  switch (orb.phase) {
    case OrbPhase.paused:
      return _paused(v, captions: captions);
    case OrbPhase.listening:
      return _listening(
        v,
        captions: captions,
        hearing: v.heard.trim().isNotEmpty || v.level > _loud,
      );
    case OrbPhase.thinking:
      if (captions && v.reply.isNotEmpty) {
        return VoiceWords(
          phase: OrbPhase.thinking,
          reply: _spans(v.reply, v.upFirst),
          hint: 'Tap the orb to cancel.',
        );
      }
      return VoiceWords(
        phase: OrbPhase.thinking,
        headline: thinkingHeadline(v.tool),
        sub: v.tool == null ? null : v.step,
        dots: true,
        hint: 'Tap the orb to cancel.',
      );
    case OrbPhase.speaking:
      final said = v.spoken.isNotEmpty ? v.spoken : v.reply;
      return VoiceWords(
        phase: OrbPhase.speaking,
        reply: captions && said.isNotEmpty ? _spans(said, v.upFirst) : null,
        upFirst: v.upFirst,
        hint: 'Tap the orb to talk over me.',
      );
  }
}

/// A microphone level above this is a voice, for the Hearing you look.
const _loud = 0.4;

VoiceWords _listening(
  VoiceState v, {
  required bool captions,
  required bool hearing,
}) {
  const hint = _swipe;
  final heard = v.heard.trim();
  if (captions && heard.isNotEmpty) {
    return VoiceWords(
      phase: OrbPhase.listening,
      hearing: true,
      transcript: _transcript(v.heard),
      hint: hint,
    );
  }
  // Contacts is off: the one line that says why a call did not start, and the
  // button that turns it on. It is a state line, so captions off keep it.
  final call = v.call;
  if (call != null && call.ask == VoiceCallAsk.off) {
    return VoiceWords(
      phase: OrbPhase.listening,
      hearing: hearing,
      headline: call.words.headline,
      openSettings: true,
      hint: hint,
    );
  }
  if (captions && v.reply.isNotEmpty) {
    // The answer stays until the person speaks. It takes the place of the
    // "Go ahead" line, so the hint says the orb is listening again.
    return VoiceWords(
      phase: OrbPhase.listening,
      reply: _spans(v.reply, v.upFirst),
      upFirst: v.upFirst,
      hint: _listeningAgain,
    );
  }
  return VoiceWords(
    phase: OrbPhase.listening,
    hearing: hearing,
    headline: "Go ahead, I'm listening",
    sub: voiceTry,
    hint: hint,
  );
}

VoiceWords _paused(VoiceState v, {required bool captions}) {
  switch (v.orb.reason) {
    case PauseReason.micOff:
      if (v.noRecognizer) {
        return const VoiceWords(
          phase: OrbPhase.paused,
          dim: true,
          headline: 'Speech recognition is off',
          sub:
              "This phone has no speech recognition to talk to Tempo. "
              'You can type in the chat.',
          hint: _orSwipe,
        );
      }
      return VoiceWords(
        phase: OrbPhase.paused,
        dim: true,
        headline: 'Microphone is off',
        sub: 'Allow it in Android settings to talk to Tempo.',
        openSettings: v.canOpenSettings,
        hint: _orSwipe,
      );
    case PauseReason.error:
      final failure = v.failure;
      if (failure != null && failure.code == 'quota_exhausted') {
        return VoiceWords(
          phase: OrbPhase.paused,
          dim: true,
          headline: failure.message,
          hint: _orSwipe,
        );
      }
      return const VoiceWords(
        phase: OrbPhase.paused,
        dim: true,
        headline: "Couldn't reach the model",
        sub: 'Your music is fine. Tap the orb to try again.',
        hint: _orSwipe,
      );
    case PauseReason.audioTaken:
      return const VoiceWords(
        phase: OrbPhase.paused,
        headline: 'Paused',
        sub: 'Another app is using the audio.',
        hint: 'Tap the orb to start again.',
      );
    case PauseReason.confirm:
      return VoiceWords(
        phase: OrbPhase.paused,
        headline: v.pending ?? v.heard,
        sub: 'Did I hear that right? Say yes, or tap the orb and say it again.',
        hint: _swipe,
      );
    case PauseReason.call:
      // A question about a call, shown whatever the captions say: it is the
      // one thing the person must see, or hear, before a call is placed.
      final call = v.call;
      return VoiceWords(
        phase: OrbPhase.paused,
        headline: call?.words.headline ?? '',
        sub: call?.words.detail,
        hint: 'Tap the orb to cancel.',
      );
    case PauseReason.waiting:
      return _waiting(v, captions: captions);
    case PauseReason.none:
      return const VoiceWords(
        phase: OrbPhase.paused,
        headline: 'Paused',
        sub: 'Tap the orb when you want to talk.',
        hint: _swipe,
      );
  }
}

/// The calm look between commands: the last answer stays, as it does while
/// the orb listens, and otherwise the orb says what wakes it.
VoiceWords _waiting(VoiceState v, {required bool captions}) {
  if (v.wakeFailed) {
    // The detector is not working: the orb listens when it is tapped.
    return VoiceWords(
      phase: OrbPhase.paused,
      headline: 'Tap the orb to talk',
      sub: v.wakeNotice
          ? 'Hey Tempo is not working on this phone, so Tempo listens '
                'when you tap.'
          : null,
      hint: _swipe,
    );
  }
  const hint = 'Say "Hey Tempo", or tap the orb. $_swipe';
  if (captions && v.reply.isNotEmpty) {
    return VoiceWords(
      phase: OrbPhase.paused,
      waiting: true,
      reply: _spans(v.reply, v.upFirst),
      upFirst: v.upFirst,
      hint: hint,
    );
  }
  return const VoiceWords(
    phase: OrbPhase.paused,
    waiting: true,
    headline: 'Say "Hey Tempo"',
    sub: 'Or tap the orb.',
    hint: hint,
  );
}

/// [text] split at its last word: the part that is done and the word still
/// being said.
({String done, String tail}) _transcript(String text) {
  final trimmed = text.trimRight();
  final cut = trimmed.lastIndexOf(' ');
  if (cut < 0) return (done: '', tail: trimmed);
  return (
    done: trimmed.substring(0, cut + 1),
    tail: trimmed.substring(cut + 1),
  );
}

final _bold = RegExp(r'\*\*(.+?)\*\*');

/// [text] with the song's name in bold, as the board sets "Neon Highways".
/// Marks the model wrote (`**name**`) become bold too. Other marks are left
/// out, as the voice leaves them out.
List<VoiceSpan> _spans(String text, TrackModel? song) {
  final spans = <VoiceSpan>[];
  var last = 0;
  for (final m in _bold.allMatches(text)) {
    if (m.start > last) spans.add(VoiceSpan(text.substring(last, m.start)));
    spans.add(VoiceSpan(m[1]!, bold: true));
    last = m.end;
  }
  if (last < text.length) spans.add(VoiceSpan(text.substring(last)));
  if (spans.length == 1 && song != null && song.title.isNotEmpty) {
    final only = spans.single.text;
    final at = only.indexOf(song.title);
    if (at >= 0) {
      return [
        if (at > 0) VoiceSpan(only.substring(0, at)),
        VoiceSpan(song.title, bold: true),
        if (at + song.title.length < only.length)
          VoiceSpan(only.substring(at + song.title.length)),
      ];
    }
  }
  return spans;
}
