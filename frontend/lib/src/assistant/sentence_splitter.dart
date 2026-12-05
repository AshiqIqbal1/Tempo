/// Cuts a reply that arrives in pieces into sentences, so speech can start at
/// the first finished one instead of after the whole reply.
///
/// A sentence ends at `.`, `!`, `?` or an ellipsis that is followed by a space
/// (with any closing quote or bracket kept in the sentence), or at a line
/// break. A full stop inside a number (`3.5`), after an initial (`J. Cole`) or
/// after a common abbreviation (`Dr.`, `e.g.`) does not end one. The end of
/// the text so far is not an end: whether `3.` is a sentence or the start of
/// `3.5` is only known when the next piece arrives, so a last sentence comes
/// out with [flush].
class SentenceSplitter {
  SentenceSplitter({this.maxChars = 240});

  /// A run this long with no sentence end is cut at a space, so a reply
  /// without punctuation is still spoken as it comes.
  final int maxChars;

  String _buffer = '';

  /// Adds the next piece of the reply and returns the sentences it finished.
  List<String> add(String piece) {
    _buffer += piece;
    return _drain(isFinal: false);
  }

  /// Returns what was waiting for its end. Call it when the reply is over, and
  /// when the text pauses for something else (a tool, a card).
  List<String> flush() => _drain(isFinal: true);

  /// Forgets what was waiting.
  void reset() => _buffer = '';

  List<String> _drain({required bool isFinal}) {
    final out = <String>[];
    while (true) {
      final cut = _nextCut(isFinal: isFinal);
      if (cut == null) break;
      final sentence = _buffer.substring(0, cut.sentenceEnd).trim();
      _buffer = _buffer.substring(cut.restStart).trimLeft();
      if (sentence.isNotEmpty) out.add(sentence);
    }
    if (isFinal) {
      final rest = _buffer.trim();
      _buffer = '';
      if (rest.isNotEmpty) out.add(rest);
    }
    return out;
  }

  static const _enders = '.!?…';
  static const _closers = '"\'”’)]}';
  static const _abbreviations = {
    'mr', 'mrs', 'ms', 'dr', 'prof', 'st', 'vs', 'jr', 'sr', 'mt', 'ft', //
    'inc', 'ltd', 'co', 'e.g', 'i.e',
  };

  ({int sentenceEnd, int restStart})? _nextCut({required bool isFinal}) {
    final s = _buffer;
    var i = 0;
    while (i < s.length) {
      final c = s[i];
      if (c == '\n') return (sentenceEnd: i, restStart: i + 1);
      if (!_enders.contains(c)) {
        i++;
        continue;
      }
      var run = i;
      while (run < s.length && _enders.contains(s[run])) {
        run++;
      }
      var end = run;
      while (end < s.length && _closers.contains(s[end])) {
        end++;
      }
      if (end == s.length) {
        // Nothing after it yet: whether it ends the sentence is not known.
        if (isFinal) return null;
        return _capped();
      }
      final followedBySpace = s[end].trim().isEmpty;
      final lone = run - i == 1 && c == '.';
      if (followedBySpace && !(lone && _isAbbreviation(s, i))) {
        return (sentenceEnd: end, restStart: end);
      }
      i = run;
    }
    return _capped();
  }

  /// The cut for a run that has grown past [maxChars], or null.
  ({int sentenceEnd, int restStart})? _capped() {
    if (_buffer.length <= maxChars) return null;
    final space = _buffer.lastIndexOf(' ', maxChars);
    final at = space <= 0 ? maxChars : space;
    return (sentenceEnd: at, restStart: at);
  }

  /// Whether the full stop at [dot] belongs to an initial or an abbreviation.
  static bool _isAbbreviation(String s, int dot) {
    var start = dot;
    while (start > 0 && RegExp(r'[A-Za-z.]').hasMatch(s[start - 1])) {
      start--;
    }
    final word = s.substring(start, dot).toLowerCase();
    if (word.isEmpty) return false;
    return (word.length == 1 && RegExp('[a-z]').hasMatch(word)) ||
        _abbreviations.contains(word);
  }
}

final _markdownLink = RegExp(r'\[([^\]]*)\]\([^)]*\)');
final _marks = RegExp(r'[*_`~]');
final _bullet = RegExp(r'^\s*(?:[-•]|#+)\s+', multiLine: true);
// Pictographs, symbols and dingbats, plus the joiner and variation selector
// that glue emoji together.
final _emoji = RegExp(
  r'[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{2B00}-\u{2BFF}\u{FE0F}\u{200D}]',
  unicode: true,
);
final _hasWord = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// [sentence] as it should be spoken: no markdown marks, link addresses or
/// emoji. Empty when nothing is left that can be said.
String speakableText(String sentence) {
  final cleaned = sentence
      .replaceAllMapped(_markdownLink, (m) => m[1] ?? '')
      .replaceAll(_bullet, '')
      .replaceAll(_marks, '')
      .replaceAll(_emoji, '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return _hasWord.hasMatch(cleaned) ? cleaned : '';
}
