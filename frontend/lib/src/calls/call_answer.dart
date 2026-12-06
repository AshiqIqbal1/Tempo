/// Reading the answer to "Call Mum, mobile?": a clear yes, a clear no, or
/// anything else.
///
/// The yes list is short on purpose (spec AC19). A call cannot be taken back,
/// and the words that are common in ordinary speech ("right", "okay", "sure",
/// "correct", "mhm") turn up in the middle of other sentences and are said to
/// a person in the room, so they do not confirm. The whole answer must be one
/// of the phrases below, after case, punctuation and extra spaces are taken
/// away: "yes but" and "yes call dad" are not a yes.
///
/// "stop" is not a no: it can be a command for the music.
library;

import 'call_prompt.dart';
import 'fold.dart';

/// What an answer said.
enum CallAnswer {
  /// Go ahead and call.
  yes,

  /// Do not call.
  no,

  /// Neither: the question is dropped and the words go on as a new message.
  other,
}

const _yes = <String>{
  'yes',
  'yeah',
  'yep',
  'yup',
  'yes please',
  'yeah please',
  'go ahead',
  'do it',
  'call',
};

// Folded text has no apostrophes, so "don't" is "dont".
const _no = <String>{
  'no',
  'nope',
  'nah',
  'cancel',
  'never mind',
  'nevermind',
  'no thanks',
  'no please',
  'dont',
  'dont call',
  'do not',
  'do not call',
};

/// The answer [said] gives.
CallAnswer readCallAnswer(String said) {
  final folded = foldText(said);
  if (_yes.contains(folded)) return CallAnswer.yes;
  if (_no.contains(folded)) return CallAnswer.no;
  return CallAnswer.other;
}

// ---------------------------------------------------------------------------
// A reply to a question that is not a yes or a no.
// ---------------------------------------------------------------------------

/// What a person says to start a new request: the first word of a sentence
/// that is not a reply to a question about a call. Any other message sent
/// while a question about a call waits is taken to be a reply to it and stays
/// on the phone, since a name in it must never reach the server. A request
/// missed here is dropped with a plain line and can be said again.
const _requestStarters = <String>{
  'play',
  'put',
  'queue',
  'add',
  'shuffle',
  'skip',
  'pause',
  'resume',
  'stop',
  'next',
  'previous',
  'volume',
  'turn',
  'set',
  'mute',
  'unmute',
  'search',
  'find',
  'show',
  'open',
  'what',
  'whats',
  'who',
  'whos',
  'which',
  'how',
  'why',
  'when',
  'where',
  'can',
  'could',
  'would',
  'will',
  'is',
  'are',
  'does',
  'did',
  'tell',
  'list',
  'create',
  'make',
  'remove',
  'delete',
  'clear',
  'repeat',
  'loop',
  'seek',
  'rewind',
  'louder',
  'quieter',
  'softer',
  'hey',
  'hi',
  'hello',
  'tempo',
  'thanks',
  'thank',
};

/// Whether [said] is clearly a new request and not a reply to a question
/// about a call.
bool looksLikeNewRequest(String said) {
  final words = foldWords(said);
  return words.isNotEmpty && _requestStarters.contains(words.first);
}

const _ordinals = <String, int>{
  'first': 0,
  '1st': 0,
  '1': 0,
  'second': 1,
  '2nd': 1,
  '2': 1,
  'third': 2,
  '3rd': 2,
  '3': 2,
  'fourth': 3,
  '4th': 3,
  '4': 3,
};

const _countWords = <String, int>{'one': 0, 'two': 1, 'three': 2, 'four': 3};

/// Words that say nothing about which one.
const _fillers = <String>{
  'the',
  'a',
  'please',
  'call',
  'on',
  'for',
  'at',
  'number',
  'option',
  'choice',
  'one',
  'her',
  'his',
  'their',
  'my',
};

/// The card [said] picks, or null. A place ("the second one", "last", "2"),
/// or words of the person's name or the number's label ("John Baker",
/// "baker", "work"). Words that fit several cards, or none, pick nothing.
int? readCallChoice(String said, List<CallOption> options) {
  final words = foldWords(said);
  if (words.isEmpty || options.isEmpty) return null;

  // By place.
  final places = <int>{};
  var onlyPlace = true;
  for (final w in words) {
    if (w == 'last') {
      places.add(options.length - 1);
    } else if (_ordinals.containsKey(w)) {
      places.add(_ordinals[w]!);
    } else if (!_fillers.contains(w)) {
      onlyPlace = false;
    }
  }
  if (places.isEmpty && onlyPlace) {
    // "one", "number two": a count with nothing else around it.
    for (final w in words) {
      final c = _countWords[w];
      if (c != null) places.add(c);
    }
  }
  if (onlyPlace && places.length == 1) {
    final at = places.single;
    return at >= 0 && at < options.length ? at : null;
  }
  if (places.isNotEmpty) return null;

  // By name or label.
  final asked = [
    for (final w in words)
      if (!_fillers.contains(w)) w,
  ];
  if (asked.isEmpty) return null;
  int? found;
  for (var i = 0; i < options.length; i++) {
    final o = options[i];
    final has = {...foldWords(o.name), ...foldWords(o.label ?? '')};
    if (asked.every(has.contains)) {
      if (found != null) return null;
      found = i;
    }
  }
  return found;
}
