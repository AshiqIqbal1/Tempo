/// Writing a name the way it sounds, loosely, so that spellings of one sound
/// meet. It is the idea of the server's song matcher
/// (`backend/internal/voice/phonetic.go`), ported to Dart and made for names
/// written in English letters from Tamil, Hindi and Arabic, and for what a
/// speech recognizer makes of a name. Everything here works on one folded
/// word at a time (see `fold.dart`).
///
/// There are three levels, from strict to loose:
///
///  * [soundKey]: the same sound spelled differently (Rahul, Rahool).
///  * [looseSoundKey]: the same consonants, any vowel (Dan, Don, Din; Sean,
///    Shaun; Muhammad, Mohammed). The vowel is what a recognizer gets wrong.
///  * [voicedSoundKey]: the same, and t and d, k and g, p and b are one
///    letter, because Tamil script has one letter for each pair and its names
///    are written either way (Senthil, Sendhil).
///
/// The matcher scores them 95, 80 and 72, so only the first can be a sure
/// match.
library;

bool _isVowel(String c) =>
    c == 'a' || c == 'e' || c == 'i' || c == 'o' || c == 'u';

/// Whether letter [i] of [r] is part of a vowel run: a, e, i, o, u, y, and a w
/// that follows a vowel and is not followed by one (the w of "Shawn", not the
/// w of "Dawood").
bool _vowelAt(List<String> r, int i) {
  final c = r[i];
  if (_isVowel(c) || c == 'y') return true;
  if (c != 'w' || i == 0 || !_isVowel(r[i - 1])) return false;
  if (i + 1 >= r.length) return true;
  final n = r[i + 1];
  return !(_isVowel(n) || n == 'y');
}

/// The one vowel a run of vowels stands for.
String _vowelClass(String run) {
  const classes = <(String, String)>[
    ('ee', 'i'),
    ('ea', 'i'),
    ('ie', 'i'),
    ('ii', 'i'),
    ('ei', 'e'),
    ('ai', 'e'),
    ('oo', 'u'),
    ('ou', 'u'),
    ('ui', 'u'),
    ('uu', 'u'),
    ('au', 'o'),
    ('oa', 'o'),
    ('oi', 'o'),
  ];
  for (final (prefix, to) in classes) {
    if (run.startsWith(prefix)) return to;
  }
  return run[0];
}

/// The rules, applied to each word:
///
///  * ph is f, ck is k, c is k (s before e, i or y), q is k (kv before u), x
///    is ks, z is s, w is v (a vowel after a vowel), and sh and ch are s;
///  * an aspirate (th, dh, bh, kh, gh, jh) is its first letter, and a silent h
///    after the first letter is dropped, as is the gh of "night";
///  * a run of vowels is one vowel: ee, ea and ie are i, ai and ei are e, oo,
///    ou and ui are u, au is o, and y is a vowel (i);
///  * a doubled letter is one, and n before b or p is m (Munbe, Mumbai).
///
/// Vowels are kept apart from each other (bat and but differ), because a key
/// with no vowels matches far too many names.
String soundKey(String word) {
  final r = word.runes.map(String.fromCharCode).toList();
  final out = <String>[];
  var i = 0;
  while (i < r.length) {
    final c = r[i];
    final next = i + 1 < r.length ? r[i + 1] : '';
    if (_vowelAt(r, i)) {
      final run = StringBuffer();
      var j = i;
      while (j < r.length && _vowelAt(r, j)) {
        final v = r[j];
        run.write(v == 'y' ? 'i' : (v == 'w' ? 'u' : v));
        j++;
      }
      out.add(_vowelClass(run.toString()));
      i = j;
      continue;
    }
    if (c == 'p' && next == 'h') {
      out.add('f');
      i += 2;
    } else if ((c == 's' || c == 'c') && next == 'h') {
      out.add('s');
      i += 2;
    } else if (c == 'c' && next == 'k') {
      out.add('k');
      i += 2;
    } else if (c == 'c') {
      out.add(next == 'e' || next == 'i' || next == 'y' ? 's' : 'k');
      i++;
    } else if (c == 'q') {
      out.add('k');
      i++;
      if (next == 'u') {
        out.add('v');
        i++;
      }
    } else if (c == 'x') {
      out.addAll(const ['k', 's']);
      i++;
    } else if (c == 'z') {
      out.add('s');
      i++;
    } else if (c == 'w') {
      out.add('v');
      i++;
    } else if (c == 'g' && next == 'h') {
      // The gh of "night" is silent; the gh of "ghar" is a g.
      if (out.isEmpty || out.last != 'i') out.add('g');
      i += 2;
    } else if (next == 'h' &&
        (c == 't' || c == 'd' || c == 'b' || c == 'k' || c == 'j')) {
      out.add(c);
      i += 2;
    } else if (c == 'h') {
      if (out.isEmpty) out.add('h');
      i++;
    } else {
      out.add(c);
      i++;
    }
  }
  final key = <String>[];
  for (var k = 0; k < out.length; k++) {
    if (k > 0 && out[k] == out[k - 1]) continue;
    key.add(out[k]);
  }
  for (var k = 0; k + 1 < key.length; k++) {
    if (key[k] == 'n' && (key[k + 1] == 'b' || key[k + 1] == 'p')) key[k] = 'm';
  }
  return key.join();
}

String _squeeze(Iterable<String> letters) {
  final b = StringBuffer();
  String? last;
  for (final c in letters) {
    if (c == last) continue;
    b.write(c);
    last = c;
  }
  return b.toString();
}

/// [soundKey] with every vowel the same: the consonants and where the vowels
/// are.
String looseSoundKey(String word) => _squeeze(
  soundKey(
    word,
  ).runes.map(String.fromCharCode).map((c) => _isVowel(c) ? 'V' : c),
);

/// [looseSoundKey] with d as t, g as k and b as p.
String voicedSoundKey(String word) => _squeeze(
  looseSoundKey(word).runes
      .map(String.fromCharCode)
      .map(
        (c) => switch (c) {
          'd' => 't',
          'g' => 'k',
          'b' => 'p',
          _ => c,
        },
      ),
);

/// Words that are one word for a person's contacts. The first of each group is
/// what the others become. Family words are one group each, so "Mum" finds a
/// contact saved as "Mom"; the rest are the many spellings of common names
/// that a key cannot join. Ibu, ayah and bapak (Indonesian and Malay) are
/// here with the English ones. Other names for mum or dad in another language
/// (Amma, Appa) are deliberately not here: no rule can know them.
const _groups = <List<String>>[
  [
    'mum',
    'mom',
    'mother',
    'mummy',
    'mommy',
    'mama',
    'mamma',
    'mam',
    'ma',
    'ibu',
  ],
  ['dad', 'daddy', 'papa', 'father', 'pa', 'ayah', 'bapak'],
  [
    'grandma',
    'granny',
    'grannie',
    'grandmother',
    'gran',
    'nan',
    'nana',
    'nanna',
  ],
  ['grandpa', 'grandad', 'granddad', 'grandfather', 'gramps'],
  ['sean', 'shaun', 'shawn', 'shon', 'shaughn'],
  [
    'mohammed',
    'muhammad',
    'mohamed',
    'mohammad',
    'mohamad',
    'muhammed',
    'muhamed',
  ],
  ['ahmed', 'ahmad'],
  ['aisha', 'ayesha', 'aysha', 'aiysha'],
  ['yusuf', 'yousef', 'youssef', 'yusef', 'yousuf'],
  ['omar', 'umar'],
  ['abdullah', 'abdulla', 'abdallah'],
  ['hussein', 'hussain', 'husain', 'hosein', 'hossein', 'husein'],
  ['ibrahim', 'ebrahim', 'ibraheem'],
  ['zainab', 'zaynab', 'zeinab', 'zaineb'],
  ['fatima', 'fatema', 'fathima', 'fatimah'],
  // Titles, as people say them and as contacts are saved.
  ['doctor', 'dr'],
  ['aunt', 'aunty', 'auntie'],
  ['mister', 'mr'],
  ['missus', 'mrs'],
  ['professor', 'prof'],
];

final Map<String, String> _canonical = {
  for (final g in _groups)
    for (final w in g) w: g.first,
};

/// [word], or the first word of its group when it is in one (see `_groups`).
String canonicalWord(String word) => _canonical[word] ?? word;

/// Family words that are also titles and family names (Ma, Pa, Ibu, Bapak,
/// Nan), so they stand for a mother, father or grandmother only as a whole
/// name, never as one word of a longer one.
const _ambiguousFamilyWords = {'ma', 'pa', 'ibu', 'bapak', 'nan'};

/// [canonicalWord] for a word of a name of [count] words: a family word in a
/// longer name is only itself when it is one of the ambiguous family words.
String canonicalNameWord(String word, int count) =>
    count > 1 && _ambiguousFamilyWords.contains(word)
        ? word
        : canonicalWord(word);
