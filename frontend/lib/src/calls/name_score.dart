/// Scoring what was said against a saved name, 0 to 100. It is the scoring of
/// the server's song matcher (`backend/internal/voice/match.go`, written up in
/// `docs/voice.md`, "How sure it is") brought to people's names, with the
/// loose sound levels and the family words of `sound.dart` added.
///
///  * 100: the same, ignoring case, spacing, accents, punctuation, emoji and
///    hidden marks. Nothing else scores 100.
///  * 95: a family word or another spelling of the name (Mum, Mom), or the
///    same sound spelled differently (Rahul, Rahool).
///  * 62 to 99: part of a longer name: the more of it was said, the higher.
///  * Up to 84: anything close, not the same, that is not the same sound: a
///    typo or two (100 less the share of letters that differ), the first
///    letters of a longer name (Dan, Daniel), and the loose levels below. Such a
///    result is never sure, whatever the arithmetic says: it is capped at
///    [closeCap]. Only the same sound (95) and a phrase whose every word is the
///    same or the same sound may be higher.
///  * 80 and 72: the same consonants with another vowel (Dan, Don), and the
///    same with Tamil's t and d, k and g, p and b as one letter. These stay
///    under the bar for a sure match.
library;

import 'dart:math' as math;

import 'fold.dart';
import 'sound.dart';

/// How a name was matched.
enum MatchKind {
  /// The same after folding.
  exact,

  /// A family word or another spelling of one name: Mum for Mom.
  alias,

  /// Whole words of the saved name: a first name, a family name, a name
  /// without the note in its brackets.
  part,

  /// Close, not the same: a typo or a sound-alike. The prompt says what was
  /// heard.
  close,
}

/// A score and how it was reached.
class Score {
  const Score(this.value, this.kind);

  final int value;
  final MatchKind kind;
}

/// Whether [a] is a better score than [b]: higher, or as high and of a kind
/// that is surer.
bool better(Score a, Score? b) =>
    b == null ||
    a.value > b.value ||
    (a.value == b.value && a.kind.index < b.kind.index);

/// The most a close match scores unless it is the same sound: one under the
/// bar for a sure match (85), so that a typo or a different vowel is always
/// "I think you mean", never a sure match.
const closeCap = 84;

const _scoreAlias = 95;
const _scoreSound = 95;
const _scoreLoose = 80;
const _scoreVoiced = 72;
const _scoreStartsWith =
    80; // the name starts with what was said, plus the share said
const _scoreInside =
    72; // what was said is inside the name, plus the share said
const _shareScore = 18; // the most that the share of the name said adds
const _similarMargin =
    70; // a word must be at least this close to count as heard
const _scorePrefix =
    70; // the name's word starts with what was said, plus the share said

/// A name or a phrase prepared for comparison.
class NameText {
  NameText(String source) : this._(foldWords(source));

  NameText._(this.words)
    : squash = words.join(),
      wkeys = [for (final w in words) soundKey(w)] {
    key = wkeys.join();
  }

  /// The folded words.
  final List<String> words;

  /// The words joined with nothing between them.
  final String squash;

  /// [soundKey] of each word, and of the words joined.
  final List<String> wkeys;
  late final String key;

  late final List<String> canon = [
    for (final w in words) canonicalNameWord(w, words.length),
  ];
  late final String canonSquash = [
    for (final w in words) canonicalWord(w),
  ].join();
  late final List<String> lkeys = [for (final w in words) looseSoundKey(w)];
  late final String lkey = lkeys.join();
  late final List<String> vkeys = [for (final w in words) voicedSoundKey(w)];
  late final String vkey = vkeys.join();

  /// This name without a first word that only points at it ("my love" is
  /// "love"), or null when it has none or nothing else.
  NameText? withoutDeterminer() {
    if (words.length < 2 || !_determiners.contains(words.first)) return null;
    return NameText._(words.sublist(1));
  }
}

const _determiners = {'my', 'the', 'our', 'his', 'her', 'their', 'your'};

final _bracketNote = RegExp(r'\s*[(\[][^)\]]*[)\]]');
final _dashNote = RegExp('\\s+[-\u2013\u2014]\\s+.*\$');
final _hasNote = RegExp('[(\\[\u2013\u2014]');

/// [name] without the notes after it: "Dan Smith (plumber)" and "Dan Smith -
/// plumber" are "Dan Smith". Null when it has none or nothing is left.
String? coreName(String name) {
  if (!_hasNote.hasMatch(name) && !name.contains(' - ')) return null;
  final core = name
      .replaceAll(_bracketNote, '')
      .replaceFirst(_dashNote, '')
      .trim();
  if (core.isEmpty || core == name) return null;
  return core;
}

/// How many edits a word of [n] letters (the shorter of the two compared) may
/// be off by. A short name is within an edit of too many other names, so it
/// must be exact.
int editBudget(int n) {
  if (n < 5) return 0;
  if (n < 7) return 1;
  if (n < 10) return 2;
  return n ~/ 4;
}

/// 100 less the share of letters that differ, or 0 when they differ by more
/// than the budget. It does not score equal strings: a caller that cares has
/// compared them already.
int editScore(String a, String b) {
  final short = math.min(a.length, b.length);
  final long = math.max(a.length, b.length);
  final budget = editBudget(short);
  if (short < 3 || long - short > budget) return 0;
  final d = _distance(a.codeUnits, b.codeUnits, budget);
  if (d < 0) return 0;
  return 100 * (long - d) ~/ long;
}

/// The number of edits between [a] and [b] if it is at most [bound], and -1
/// otherwise. An edit is the insertion, deletion or substitution of a letter,
/// or the swap of two neighbours (optimal string alignment).
int _distance(List<int> a, List<int> b, int bound) {
  final n = a.length, m = b.length;
  if ((n - m).abs() > bound) return -1;
  var prev2 = List<int>.filled(m + 1, 0);
  var prev = List<int>.generate(m + 1, (j) => j);
  var cur = List<int>.filled(m + 1, 0);
  for (var i = 1; i <= n; i++) {
    cur[0] = i;
    var rowMin = i;
    for (var j = 1; j <= m; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      var v = math.min(
        math.min(prev[j] + 1, cur[j - 1] + 1),
        prev[j - 1] + cost,
      );
      if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) {
        v = math.min(v, prev2[j - 2] + 1);
      }
      cur[j] = v;
      if (v < rowMin) rowMin = v;
    }
    if (rowMin > bound) return -1;
    final t = prev2;
    prev2 = prev;
    prev = cur;
    cur = t;
  }
  return prev[m] > bound ? -1 : prev[m];
}

/// How close word [i] of [q] is to word [j] of [n], 0 to 100.
int _wordSimilarity(NameText q, int i, NameText n, int j) {
  final a = q.words[i], b = n.words[j];
  if (a == b) return 100;
  var best = q.canon[i] == n.canon[j] ? _scoreAlias : 0;
  best = math.max(best, editScore(a, b));
  final ka = q.wkeys[i], kb = n.wkeys[j];
  if (ka == kb && ka.length >= 2) {
    best = math.max(best, _scoreSound);
  } else {
    final s = editScore(ka, kb);
    if (s > 0) best = math.max(best, s * _scoreSound ~/ 100);
  }
  if (a.length >= 3 && b.length >= 3) {
    if (q.lkeys[i] == n.lkeys[j]) {
      best = math.max(best, _scoreLoose);
    } else if (a.length >= 5 && b.length >= 5 && q.vkeys[i] == n.vkeys[j]) {
      best = math.max(best, _scoreVoiced);
    }
  }
  // The first letters of a longer word: Dan for Daniel, Chris for Christopher.
  // Three letters at least, since two start too many names (Jo, Al). A guess.
  if (a.length >= 3 && b.length > a.length && b.startsWith(a)) {
    best = math.max(best, _scorePrefix + 9 * a.length ~/ b.length);
  }
  return best;
}

/// Scores a phrase that is made of the words of the name: part of it, in order
/// or not, or the same words with a typo or a different spelling.
Score? _wordsScore(NameText q, NameText n) {
  final qn = q.words.length, nn = n.words.length;
  if (qn == 0 || nn == 0 || qn > nn) return null;
  final share = _shareScore * q.squash.length ~/ n.squash.length;

  // Whole words, next to each other: "dan" in "Dan Smith".
  if (qn < nn) {
    for (var i = 0; i + qn <= nn; i++) {
      var run = true;
      for (var k = 0; k < qn && run; k++) {
        run = q.words[k] == n.words[i + k] || q.canon[k] == n.canon[i + k];
      }
      if (run) {
        return Score(
          (i == 0 ? _scoreStartsWith : _scoreInside) + share,
          MatchKind.part,
        );
      }
    }
  }

  // Every word of the phrase is a word of the name, whatever the order, or is
  // close to one. Each word of the phrase needs a word of its own.
  final used = List<bool>.filled(nn, false);
  var sum = 0, weight = 0, matched = 0, last = -1;
  var inOrder = true, plain = true, strong = true;
  for (var i = 0; i < qn; i++) {
    var bestSim = 0, bestAt = -1;
    for (var j = 0; j < nn; j++) {
      if (used[j]) continue;
      final s = _wordSimilarity(q, i, n, j);
      if (s > bestSim) {
        bestSim = s;
        bestAt = j;
      }
    }
    if (bestSim < _similarMargin) return null;
    if (bestSim < _scoreSound) strong = false;
    used[bestAt] = true;
    sum += bestSim * q.words[i].length;
    weight += q.words[i].length;
    matched += n.words[bestAt].length;
    if (bestAt < last) inOrder = false;
    last = bestAt;
    if (q.words[i] != n.words[bestAt] && q.canon[i] != n.canon[bestAt]) {
      plain = false;
    }
  }
  final avg = sum ~/ weight;
  final kind = plain ? MatchKind.part : MatchKind.close;
  // A close phrase with a word that is only near (a typo, another vowel, the
  // first letters) is a guess; every word the same or the same sound is not.
  final cap = kind == MatchKind.close && !strong ? closeCap : 99;
  if (qn == nn && inOrder) return Score(math.min(avg, cap), kind);
  final coverage =
      80 +
      20 *
          matched ~/
          n
              .squash
              .length; // the words of the name left unsaid cost up to a fifth
  var got = avg * coverage ~/ 100;
  if (!inOrder) got = got * 9 ~/ 10;
  return Score(math.min(got, cap), kind);
}

/// Scores what was said, [q], against a name, [n]: null when they have
/// nothing to do with each other.
Score? scoreNames(NameText q, NameText n) {
  if (q.squash.isEmpty || n.squash.isEmpty) return null;
  if (q.squash == n.squash) return const Score(100, MatchKind.exact);
  Score? best;
  // A close score is capped at [closeCap] unless [same] says the sound is the
  // same (the strict sound key is equal), which is the only way it reaches 95.
  void offer(int value, MatchKind kind, {bool same = false}) {
    if (value <= 0) return;
    final cap = kind == MatchKind.close && !same ? closeCap : 99;
    final s = Score(math.min(value, cap), kind);
    if (better(s, best)) best = s;
  }

  if (q.canonSquash == n.canonSquash) offer(_scoreAlias, MatchKind.alias);
  offer(editScore(q.squash, n.squash), MatchKind.close);
  if (q.key == n.key && q.key.length >= 3) {
    offer(_scoreSound, MatchKind.close, same: true);
  } else {
    offer(editScore(q.key, n.key) * _scoreSound ~/ 100, MatchKind.close);
  }
  if (q.lkey == n.lkey && q.lkey.length >= 3) {
    offer(_scoreLoose, MatchKind.close);
  }
  if (q.vkey == n.vkey && q.squash.length >= 5 && n.squash.length >= 5) {
    offer(_scoreVoiced, MatchKind.close);
  }
  // The words path has capped itself: it knows whether every word was the
  // same or the same sound.
  final w = _wordsScore(q, n);
  if (w != null) offer(w.value, w.kind, same: true);
  return best;
}
