/// What the recognizer has said in one listen, kept whole.
///
/// A phone's recognizer does not always send the whole sentence in each
/// result. After a pause it may start again with only the new words, so a
/// result replaces the one before it only when it is the same stretch of
/// speech, and is added after it when it is not. [text] is then everything
/// said so far, never only the last phrase.
///
/// The words are the only thing there is to go on, so which of the two a
/// result is comes down to a rule. A result goes on with the stretch of speech
/// ("segment") before it when
///
///  * it holds all of that segment's words, in a row (it grew, or it is the
///    same), or
///  * it starts with the same word (it is a revision: "play moon bay" then
///    "play munbe vaa"), unless the recognizer said that segment was finished.
///
/// Or it starts with every word of the finished segments and goes on (a final
/// result that says the whole sentence again), and it then replaces them all.
/// Otherwise it starts a new segment, and the one before it is kept as it was.
/// Words are compared without case or punctuation.
///
/// Limits, all about what words alone can tell:
///  * A new segment that starts with the same word as the one before it looks
///    like a revision of it, so the earlier segment is replaced, unless the
///    recognizer marked that segment finished (an intermediate result).
///  * A revision that changes the first word looks like a new segment, so both
///    are kept ("plea moon" then "play moon bay" gives "plea moon play moon
///    bay").
///  * A new segment that starts with every word of the finished ones and goes
///    on looks like the whole sentence said again, so it replaces them.
class SpeechTranscript {
  final List<_Segment> _done = [];
  _Segment? _current;
  bool _closed = false;

  /// Everything said so far, the finished segments and the one going on.
  String get text => segments.join(' ');

  /// The stretches of speech [text] is made of, in order, as the recognizer
  /// said them. A revised first word is a stretch of its own ("cool", "call
  /// mum"), which is how a listener can tell it from the sentence.
  List<String> get segments => [
    ..._done.map((s) => s.text),
    if (_current != null) _current!.text,
  ];

  /// The lowest confidence the recognizer gave to any segment, ignoring the
  /// ones it gave none for. Zero when it gave none at all.
  double get confidence {
    final all = [
      ..._done,
      ?_current,
    ].map((s) => s.confidence).where((c) => c > 0);
    return all.isEmpty ? 0 : all.reduce((a, b) => a < b ? a : b);
  }

  /// Nothing has been said, or only blanks.
  bool get isEmpty => _current == null;

  /// Takes what the recognizer sent. [segmentDone] is true when it said the
  /// segment these words are in is finished. A blank result adds nothing and
  /// takes nothing away; it returns false.
  bool add(String words, {double confidence = 0, bool segmentDone = false}) {
    final said = words.trim().replaceAll(_spaces, ' ');
    final saidWords = _wordsOf(said);
    if (saidWords.isEmpty) return false;
    final next = _Segment(said, saidWords, confidence);
    final current = _current;
    if (current == null) {
      _current = next;
    } else if (_saysItAllAgain(saidWords)) {
      _done.clear();
      _current = next;
    } else if (_goesOn(current.words, saidWords)) {
      _current = next;
    } else {
      _done.add(current);
      _current = next;
    }
    _closed = segmentDone;
    return true;
  }

  /// Starts again with nothing said.
  void clear() {
    _done.clear();
    _current = null;
    _closed = false;
  }

  /// The words start with all the finished segments and have more after them,
  /// as a final result does when it holds the whole sentence.
  bool _saysItAllAgain(List<String> now) {
    if (_done.isEmpty) return false;
    final finished = _done.expand((s) => s.words).toList();
    return now.length > finished.length && _startsWith(now, finished);
  }

  bool _goesOn(List<String> before, List<String> now) {
    if (_containsRun(now, before)) return true;
    if (_closed) return false;
    return now.first == before.first;
  }
}

class _Segment {
  _Segment(this.text, this.words, this.confidence);

  final String text;
  final List<String> words;
  final double confidence;
}

final _spaces = RegExp(r'\s+');
final _notLetterOrDigit = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// The words of [text], lower case, with no punctuation.
List<String> _wordsOf(String text) => text
    .toLowerCase()
    .split(_spaces)
    .map((w) => w.replaceAll(_notLetterOrDigit, ''))
    .where((w) => w.isNotEmpty)
    .toList();

bool _startsWith(List<String> words, List<String> start) {
  if (start.length > words.length) return false;
  for (var i = 0; i < start.length; i++) {
    if (words[i] != start[i]) return false;
  }
  return true;
}

/// [run] is somewhere in [words], in a row.
bool _containsRun(List<String> words, List<String> run) {
  for (var at = 0; at + run.length <= words.length; at++) {
    if (_startsWith(words.sublist(at), run)) return true;
  }
  return false;
}
