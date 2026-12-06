/// Reading a sentence for a call: "call Mum", "hey tempo, can you give my dad
/// a ring on his mobile". Pure text in, a request out. It reads only the
/// forms listed in `README.md`; anything else is not a call to this reader and
/// carries on as before.
///
/// A sentence that starts with a call verb is a call even when no contact has
/// that name ("call me maybe" asks for a contact called "me maybe"): the
/// app answers on the phone and never sends it on, so a name that was meant
/// for a contact cannot reach the server or the assistant by a near miss
/// (owner decision Q4). The song needs "play call me maybe".
///
/// There are two deliberate exceptions, both commands for the music: `dial`
/// followed by down, it, volume, or up or back and more ("dial it down"), and
/// `call` followed by it, this, that or "the playlist" ("call it Road Trip").
/// They are not calls and go on to the assistant.
library;

import 'fold.dart';

/// Which of a contact's numbers a person asked for ("on mobile").
enum NumberLabel { mobile, home, work }

/// What a call sentence asks for.
class CallRequest {
  const CallRequest({
    this.name = '',
    this.label,
    this.dialsDigits = false,
    this.alternative,
  });

  /// The name as it was said or typed, with the words around it taken off
  /// ("call my mum on her mobile" is "mum"). Empty when the sentence names
  /// nobody ("call"), and then the app asks who.
  final String name;

  /// The number asked for, or null.
  final NumberLabel? label;

  /// The sentence asks for digits ("call 0412 345 678", "call nine one one"),
  /// which v1 does not dial: it only calls contacts.
  final bool dialsDigits;

  /// Another reading to try when [name] finds nobody. "call mum mobile" is a
  /// contact called "mum mobile" first, and "mum" on her mobile second,
  /// because people save contacts both ways.
  final CallRequest? alternative;

  bool get hasName => name.isNotEmpty;

  // Not the name: a stray print of this must not write it down.
  @override
  String toString() => 'CallRequest';
}

// ---------------------------------------------------------------------------
// The words. Every list is folded text: lower case, no apostrophes.
// ---------------------------------------------------------------------------

List<List<String>> _phrases(List<String> items) =>
    items.map((s) => s.split(' ')).toList()
      ..sort((a, b) => b.length.compareTo(a.length));

/// Polite and wake words in front of a command. A longer phrase is tried
/// before a shorter one that starts it.
final _leadFillers = _phrases(const [
  'hey tempo',
  'hi tempo',
  'hello tempo',
  'ok tempo',
  'okay tempo',
  'tempo',
  'hey',
  'hi',
  'hello',
  'ok',
  'okay',
  'yo',
  'please',
  'kindly',
  'can you',
  'could you',
  'would you',
  'will you',
  'can u',
  'could u',
  'would u',
  'i want you to',
  'i need you to',
  'i would like you to',
  'id like you to',
  'i want to',
  'i wanna',
  'i would like to',
  'id like to',
  'i need to',
  'i have to',
  'i gotta',
  'i got to',
  'can i',
  'could i',
  'may i',
  'let me',
  'lets',
  'let us',
  'go ahead and',
  'go and',
  'just',
  'now',
  'quickly',
  'possibly',
  'actually',
  'go',
  // Text-speak and the sounds people make while they think.
  'pls',
  'plz',
  'so',
  'um',
  'uh',
  'well',
  'alright',
  // Folded text has no apostrophes: "I'll" is "ill", "I'd better" is "id
  // better", "I'm gonna" is "im gonna".
  'ill',
  'gonna',
  'im gonna',
  'i should',
  'i must',
  'id better',
  'im trying to',
  'would you mind',
  'do you mind',
  'help me',
  'try and',
  'do me a favour and',
  'do me a favor and',
  'can i get you to',
  'could i get you to',
]);

/// Polite words at the end. One is only taken off when something is left.
final _tailFillers = _phrases(const [
  'please',
  'now',
  'right now',
  'for me',
  'thanks',
  'thank you',
  'tempo',
  'if you can',
  'if you could',
  'asap',
  'on speaker',
  'on speakerphone',
  'on loudspeaker',
  'on the speaker',
  'right away',
  'straight away',
  'immediately',
  'quickly',
]);

const _verbs = {
  'call',
  'calling',
  'phone',
  'phoning',
  'ring',
  'ringing',
  'dial',
  'dialing',
  'dialling',
  'telephone',
  'contact',
};

/// "dial down the volume" is about the volume, not a call.
const _dialVerbs = {'dial', 'dialing', 'dialling'};

/// "voice call mum". Not "video call mum": that is not a plain call.
const _kindsOfCall = {'voice', 'audio', 'normal', 'regular'};

const _ingVerbs = {'calling', 'phoning', 'ringing', 'dialing', 'dialling'};

/// "give mum a call/ring/buzz".
const _callNouns = {'call', 'ring', 'buzz', 'bell', 'shout'};

/// "make a quick phone call", "give mum a missed call".
const _callAdjectives = {
  'phone',
  'telephone',
  'voice',
  'quick',
  'short',
  'little',
  'proper',
  'normal',
  'regular',
  'missed',
};

const _makeVerbs = {'make', 'place', 'start', 'initiate'};

/// Said after the name: "call mum back", "ring dad up".
const _trailing = {'up', 'back', 'again'};

/// In front of a name and not part of it: "call my mum".
const _determiners = {'my', 'the', 'our', 'his', 'her', 'their', 'your'};

/// Words that name nobody.
const _nobody = {
  'him',
  'her',
  'them',
  'someone',
  'somebody',
  'anyone',
  'anybody',
  'back',
  'up',
  'again',
};

const _preps = {'on', 'at', 'via', 'using'};

/// In front of a label word: "on her mobile".
const _labelDeterminers = {
  'her',
  'his',
  'their',
  'the',
  'my',
  'your',
  'a',
  'an',
  'our',
};

const _labelWords = <String, NumberLabel>{
  'mobile': NumberLabel.mobile,
  'cell': NumberLabel.mobile,
  'cellphone': NumberLabel.mobile,
  'work': NumberLabel.work,
  'office': NumberLabel.work,
  'business': NumberLabel.work,
  'home': NumberLabel.home,
  'house': NumberLabel.home,
  'landline': NumberLabel.home,
};

/// After a label word: "on her work number".
const _labelNouns = {'phone', 'number', 'line'};

const _digitWords = {
  'zero',
  'oh',
  'one',
  'two',
  'three',
  'four',
  'five',
  'six',
  'seven',
  'eight',
  'nine',
};

// ---------------------------------------------------------------------------
// Reading
// ---------------------------------------------------------------------------

/// One folded word of the sentence, and where it came from.
class _W {
  const _W(this.word, this.chunk, {this.bare, this.stripS = false});

  final String word;

  /// Which whitespace-separated piece of the sentence it is from, so the name
  /// can be shown as it was written.
  final int chunk;

  /// The word without a possessive 's, when it had one: "mum's" is "mum".
  final String? bare;

  /// The shown piece loses its 's.
  final bool stripS;
}

final _possessive = RegExp("['’]s\$", caseSensitive: false);
final _numeric = RegExp(r'^\p{Nd}+$', unicode: true);

/// [sentence] as a call request, or null when it is not a call sentence.
CallRequest? readCallPhrase(String sentence) {
  final chunks = sentence
      .trim()
      .split(RegExp(r'\s+'))
      .where((c) => c.isNotEmpty)
      .toList();
  final ws = <_W>[];
  final counts = <int>[];
  for (var c = 0; c < chunks.length; c++) {
    final words = foldWords(chunks[c]);
    counts.add(words.length);
    for (var k = 0; k < words.length; k++) {
      final w = words[k];
      final possessive =
          k == words.length - 1 &&
          w.length > 1 &&
          w.endsWith('s') &&
          _possessive.hasMatch(chunks[c]);
      ws.add(_W(w, c, bare: possessive ? w.substring(0, w.length - 1) : null));
    }
  }
  final w = [for (final x in ws) x.word];

  var i = 0;
  var e = w.length;
  bool at(int k, List<String> phrase, int end) {
    if (k + phrase.length > end) return false;
    for (var n = 0; n < phrase.length; n++) {
      if (w[k + n] != phrase[n]) return false;
    }
    return true;
  }

  for (var changed = true; changed;) {
    changed = false;
    for (final f in _leadFillers) {
      if (at(i, f, e)) {
        i += f.length;
        changed = true;
      }
    }
  }
  for (var changed = true; changed;) {
    changed = false;
    for (final f in _tailFillers) {
      if (e - f.length > i && at(e - f.length, f, e)) {
        e -= f.length;
        changed = true;
      }
    }
  }
  if (i >= e) return null;

  String word(int k) => k >= i && k < e ? w[k] : '';

  // "start calling mum", "try to call mum".
  if (const {'start', 'begin', 'try'}.contains(word(i))) {
    if (_ingVerbs.contains(word(i + 1))) {
      i += 1;
    } else if (word(i + 1) == 'to' && _verbs.contains(word(i + 2))) {
      i += 2;
    }
  }

  final List<_W> region;
  final verb = word(i);
  if (_kindsOfCall.contains(verb) && word(i + 1) == 'call') {
    // "voice call mum".
    region = ws.sublist(i + 2, e);
  } else if (_verbs.contains(verb)) {
    var j = i + 1;
    if (_dialVerbs.contains(verb)) {
      // "dial down the volume", "dial it back", "dial up the bass", "dial the
      // volume down to 30": turning something, not calling anyone. "dial up"
      // on its own still asks who to call, like "call up".
      var n = j;
      while (_determiners.contains(word(n))) {
        n++;
      }
      final next = word(n);
      if (next == 'down' || next == 'it' || next == 'volume') return null;
      if ((next == 'up' || next == 'back') &&
          n == j &&
          word(n + 1).isNotEmpty) {
        return null;
      }
    }
    if ((verb == 'phone' || verb == 'telephone') && word(j) == 'call') {
      j++;
      if (word(j) == 'to' || word(j) == 'with') j++;
    } else if (word(j) == 'up' || word(j) == 'back') {
      j++;
    }
    if (verb == 'call') {
      // "call it a night", "call this playlist Gym Mix": naming a thing, not
      // asking for a contact. The one place a sentence that starts with
      // "call" is not read as a call (see the library comment).
      final first = word(j);
      if (first == 'it' || first == 'this' || first == 'that') return null;
      if ((first == 'the' || first == 'my') && word(j + 1) == 'playlist') {
        return null;
      }
    }
    region = ws.sublist(j, e);
  } else if (verb == 'give' || verb == 'giving') {
    // "give mum a call", "give a ring to dad".
    List<_W>? found;
    for (var k = i + 1; k < e - 1 && found == null; k++) {
      if (w[k] != 'a') continue;
      var n = k + 1;
      while (n < e && _callAdjectives.contains(w[n])) {
        n++;
      }
      if (n < e && _callNouns.contains(w[n])) {
        var after = ws.sublist(n + 1, e);
        if (k == i + 1 &&
            after.isNotEmpty &&
            (after.first.word == 'to' || after.first.word == 'for')) {
          after = after.sublist(1);
        }
        found = [...ws.sublist(i + 1, k), ...after];
      }
    }
    if (found == null) return null;
    region = found;
  } else if (verb == 'get') {
    // "get hold of dad", "get dad on the phone", "get me through to dad".
    var j = i + 1;
    if (word(j) == 'a') j++;
    if (word(j) == 'hold' && word(j + 1) == 'of') {
      return _finish(ws.sublist(j + 2, e), chunks, counts);
    }
    j = i + 1;
    if (word(j) == 'me') j++;
    if (word(j) == 'through' && word(j + 1) == 'to') {
      region = ws.sublist(j + 2, e);
    } else if (e - j >= 2 && (w[e - 1] == 'phone' || w[e - 1] == 'line')) {
      var m = e - 2;
      if (w[m] == 'the') m--;
      if (m < j || w[m] != 'on') return null;
      region = ws.sublist(j, m);
    } else {
      return null;
    }
  } else if (verb == 'put' &&
      word(i + 1) == 'me' &&
      word(i + 2) == 'through' &&
      word(i + 3) == 'to') {
    region = ws.sublist(i + 4, e);
  } else if (verb == 'connect' &&
      word(i + 1) == 'me' &&
      (word(i + 2) == 'to' || word(i + 2) == 'with')) {
    region = ws.sublist(i + 3, e);
  } else if (_makeVerbs.contains(verb)) {
    // "make a call to mum", "start a call with mum".
    var j = i + 1;
    if (word(j) == 'a' || word(j) == 'the') j++;
    while (_callAdjectives.contains(word(j))) {
      j++;
    }
    if (word(j) != 'call') return null;
    j++;
    if (word(j) == 'to' || word(j) == 'with' || word(j) == 'for') j++;
    region = ws.sublist(j, e);
  } else {
    return null;
  }
  return _finish(region, chunks, counts);
}

/// Whether [r] reads "[her] work [phone]": some label words and nouns, and
/// the label of the first label word. With [nounsAlone] "[her] phone" is
/// fine too and has no label.
(bool, NumberLabel?) _labelPhrase(List<String> r, {required bool nounsAlone}) {
  var k = 0;
  while (k < r.length && _labelDeterminers.contains(r[k])) {
    k++;
  }
  if (k == r.length) return (false, null);
  NumberLabel? label;
  for (; k < r.length; k++) {
    final l = _labelWords[r[k]];
    if (l != null) {
      label ??= l;
    } else if (!_labelNouns.contains(r[k])) {
      return (false, null);
    }
  }
  return label != null ? (true, label) : (nounsAlone, null);
}

/// The name and label at the end of the sentence's words after the verb:
/// "mum on her mobile" and "mum's work number".
({List<_W> name, NumberLabel? label})? _labelClause(List<_W> name) {
  for (var p = name.length - 2; p >= 1; p--) {
    if (!_preps.contains(name[p].word)) continue;
    final (ok, label) = _labelPhrase([
      for (final x in name.sublist(p + 1)) x.word,
    ], nounsAlone: true);
    if (ok) return (name: name.sublist(0, p), label: label);
  }
  for (var p = name.length - 1; p >= 0; p--) {
    final bare = name[p].bare;
    if (bare == null) continue;
    final (ok, label) = _labelPhrase([
      for (final x in name.sublist(p + 1)) x.word,
    ], nounsAlone: true);
    if (!ok) continue;
    return (
      name: [...name.sublist(0, p), _W(bare, name[p].chunk, stripS: true)],
      label: label,
    );
  }
  return null;
}

/// Whether [words] are digits: typed ("0412 345 678") or said ("nine one
/// one", "triple zero"), three or more of them. A name with a number in it
/// ("mum 2", "7 eleven") is a name.
bool _isDigits(List<String> words) {
  var count = 0;
  for (final w in words) {
    if (_numeric.hasMatch(w)) {
      count += w.runes.length;
    } else if (_digitWords.contains(w)) {
      count += 1;
    } else if (w == 'double') {
      count += 1;
    } else if (w == 'triple') {
      count += 2;
    } else if (w != 'plus') {
      return false;
    }
  }
  return count >= 3;
}

final _leadingMarks = RegExp('^["“”\'‘’]+');
final _trailingMarks = RegExp('[.,;:!?"“”\'‘’]+\$');

/// The name as it was written: each piece of the sentence once, without the
/// quotes or the full stop around it. A piece that holds more than the name
/// ("call-mum" holds the verb) is shown as its folded words instead.
String _display(List<_W> name, List<String> chunks, List<int> counts) {
  final order = <int>[];
  final words = <int, List<String>>{};
  final strip = <int>{};
  for (final x in name) {
    if (!order.contains(x.chunk)) order.add(x.chunk);
    (words[x.chunk] ??= []).add(x.word);
    if (x.stripS) strip.add(x.chunk);
  }
  return order
      .map((c) {
        if (words[c]!.length < counts[c]) return words[c]!.join(' ');
        var s = chunks[c];
        if (strip.contains(c)) s = s.replaceFirst(_possessive, '');
        return s
            .replaceFirst(_leadingMarks, '')
            .replaceFirst(_trailingMarks, '');
      })
      .where((s) => s.isNotEmpty)
      .join(' ');
}

CallRequest _finish(List<_W> region, List<String> chunks, List<int> counts) {
  var name = [...region];
  while (name.isNotEmpty && _trailing.contains(name.last.word)) {
    name.removeLast();
  }
  NumberLabel? label;
  final clause = _labelClause(name);
  if (clause != null) {
    name = [...clause.name];
    label = clause.label;
  }
  while (name.isNotEmpty && _determiners.contains(name.first.word)) {
    name.removeAt(0);
  }
  if (name.every((x) => _nobody.contains(x.word))) name = [];

  final digits = _isDigits([for (final x in name) x.word]);

  // "mum mobile": a contact with that name, or mum on her mobile.
  CallRequest? alternative;
  if (label == null && !digits && name.length >= 2) {
    var n = name.length;
    while (n > 1 &&
        _labelNouns.contains(name[n - 1].word) &&
        !_labelWords.containsKey(name[n - 1].word)) {
      n--;
    }
    final l = n >= 2 ? _labelWords[name[n - 1].word] : null;
    if (l != null) {
      alternative = CallRequest(
        name: _display(name.sublist(0, n - 1), chunks, counts),
        label: l,
      );
    }
  }
  return CallRequest(
    name: _display(name, chunks, counts),
    label: label,
    dialsDigits: digits,
    alternative: alternative,
  );
}
