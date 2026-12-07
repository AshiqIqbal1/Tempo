/// Voice mode's side of a call: what a spoken answer to a question about a
/// call means, and the words of the question, said and shown.
///
/// Everything here is pure text work on the question the chat holds
/// ([CallPrompt]). A question is answered on the phone: the words that answer
/// it are read here and never leave. Anything that is not a clear answer is
/// [CallReplyKind.unclear], and voice mode asks again once and then drops the
/// call, so it can never be passed on to the server as a sentence.
///
/// A number is shown and never said (spec P10). Where the chat's own sentence
/// would say the end of a number ("number ending 0161"), the spoken sentence
/// says the place instead ("the first number"), and the screen keeps the
/// digits so the two can still be told apart.
library;

import 'call_answer.dart';
import 'call_prompt.dart';
import 'fold.dart';

/// What a spoken answer came to.
enum CallReplyKind {
  /// A clear yes: go on.
  yes,

  /// A clear no: stop.
  no,

  /// One of the cards was chosen: see [CallReply.index].
  pick,

  /// The words are a name, for "Who should I call?".
  name,

  /// Neither: not an answer to this question.
  unclear,
}

class CallReply {
  const CallReply(this.kind, [this.index = -1]);

  final CallReplyKind kind;

  /// The card that was chosen, for [CallReplyKind.pick].
  final int index;

  @override
  bool operator ==(Object other) =>
      other is CallReply && other.kind == kind && other.index == index;

  @override
  int get hashCode => Object.hash(kind, index);

  @override
  String toString() => 'CallReply($kind)';
}

const _unclear = CallReply(CallReplyKind.unclear);

/// Said after a question about a call: the speech recognizer of most phones
/// sends what it hears to its maker's online service, unless the phone has an
/// offline pack. Tempo does not control that, so it says so (spec Q7).
const callSpeechNote =
    "Your phone's speech recognizer may use its maker's online service.";

/// What to say when an answer was not clear, once.
String retryLine(CallPrompt prompt) =>
    prompt is CallChoose ? 'Sorry, which one?' : 'Sorry, please say yes or no.';

/// A question, in the three places voice mode puts it.
class CallWords {
  const CallWords({required this.say, required this.headline, this.detail});

  /// What is said aloud. Never a digit.
  final String say;

  /// The main line under the orb.
  final String headline;

  /// The small line under it: the number, the cards, how to answer.
  final String? detail;
}

/// The words of [prompt]. [unsure] says the recognizer was not sure of the
/// sentence that began the call, so the question says what it heard (one
/// question, not "did I hear that right" and then another).
CallWords callWords(CallPrompt prompt, {bool unsure = false}) {
  switch (prompt) {
    case CallConfirm():
      final heard = prompt.heard.isNotEmpty ? prompt.heard : prompt.name;
      // A guess already says what was heard.
      final line = unsure && !prompt.guess
          ? 'I heard "$heard". ${prompt.line}'
          : prompt.line;
      final tag = prompt.international ? ' · International' : '';
      return CallWords(
        say: line,
        headline: line,
        detail: '${prompt.number}$tag\nSay yes to call, or no.',
      );
    case CallChoose():
      final cards = [
        for (final o in prompt.options)
          [
            if (!prompt.forNumbers) o.name,
            if (o.label != null) o.label!,
            if (o.maskedNumber != null) o.maskedNumber!,
          ].join(' · '),
      ];
      return CallWords(
        say: prompt.forNumbers
            ? _withoutDigits(prompt.line)
            : '${prompt.line} ${_names(prompt)}.',
        headline: prompt.line,
        detail: '${cards.join('\n')}\nSay which one, or no.',
      );
    case CallExplain():
      return CallWords(
        say: '${prompt.line} $callSpeechNote Say yes to go on.',
        headline: prompt.line,
        detail: '$callSpeechNote\nSay yes to go on, or no.',
      );
    case CallPhoneExplain():
      return CallWords(
        say: '${prompt.line} Say yes to go on.',
        headline: prompt.line,
        detail: 'Say yes to go on, or no.',
      );
    case CallWho():
      return CallWords(
        say: prompt.line,
        headline: prompt.line,
        detail: 'Say a name from your contacts, or no.',
      );
    case CallContactsOff():
      return CallWords(say: prompt.line, headline: prompt.line);
  }
}

/// "John Adams, John Baker or John Chen". The same name twice is told apart
/// by the label of the number.
String _names(CallChoose prompt) {
  final folded = [for (final o in prompt.options) foldText(o.name)];
  final titles = [
    for (var i = 0; i < prompt.options.length; i++)
      folded.where((f) => f == folded[i]).length > 1 &&
              (prompt.options[i].label ?? '').isNotEmpty
          ? '${prompt.options[i].name}, ${prompt.options[i].label!.toLowerCase()}'
          : prompt.options[i].name,
  ];
  return joinChoices(titles);
}

const _places = ['first', 'second', 'third', 'fourth'];

final _ending = RegExp(r'number ending \d+');

/// [line] with each "number ending 0161" said by place: "the first number".
String _withoutDigits(String line) {
  var n = 0;
  return line.replaceAllMapped(_ending, (_) {
    final place = n < _places.length ? 'the ${_places[n]} number' : 'another';
    n++;
    return place;
  });
}

// ---------------------------------------------------------------------------
// Reading an answer
// ---------------------------------------------------------------------------

/// What [said] means as an answer to [prompt].
CallReply readCallReply(String said, CallPrompt prompt) {
  final answer = readCallAnswer(said);
  switch (prompt) {
    case CallConfirm() || CallExplain() || CallPhoneExplain():
      return switch (answer) {
        CallAnswer.yes => const CallReply(CallReplyKind.yes),
        CallAnswer.no => const CallReply(CallReplyKind.no),
        CallAnswer.other => _unclear,
      };
    case CallContactsOff():
      return answer == CallAnswer.no
          ? const CallReply(CallReplyKind.no)
          : _unclear;
    case CallWho():
      // Anything but a no is the name.
      return answer == CallAnswer.no
          ? const CallReply(CallReplyKind.no)
          : foldText(said).isEmpty
          ? _unclear
          : const CallReply(CallReplyKind.name);
    case CallChoose():
      if (answer == CallAnswer.no || _noChoice.contains(foldText(said))) {
        return const CallReply(CallReplyKind.no);
      }
      final index = _pick(said, prompt);
      return index == null ? _unclear : CallReply(CallReplyKind.pick, index);
  }
}

// Said to a list of cards to say none of them.
const _noChoice = {'neither', 'none', 'none of them', 'nobody', 'no one'};

// Said by voice, a count is a word where it would be typed as a digit, and
// "the one called Chen" has two words that name nobody.
const _spoken = {'two': '2', 'three': '3', 'four': '4'};
const _naming = {'called', 'named'};

int? _pick(String said, CallChoose prompt) {
  final words = [
    for (final w in foldWords(said))
      if (!_naming.contains(w)) _spoken[w] ?? w,
  ];
  return readCallChoice(words.join(' '), prompt.options);
}
