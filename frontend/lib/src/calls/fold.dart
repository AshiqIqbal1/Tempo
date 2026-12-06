/// Folding makes two spellings of a name compare equal, the same idea as the
/// server's song matcher (`backend/internal/db/fold.go`) with what a person's
/// contact list adds: emoji, hidden direction marks and decomposed accents.
///
/// A folded text is lower case, has no accents, apostrophes, emoji or hidden
/// characters, writes full width and mathematical (styled) letters and digits
/// as plain ones, and has single spaces between words and none at the ends.
/// Folding is idempotent.
library;

/// The accented forms of each lower case Latin letter. The same table the
/// server's fold uses, so a name folds here the way a song title folds there.
const _accented = <String, String>{
  'a': 'àáâãäåāăąǎǟǡǻȁȃȧḁạảấầẩẫậắằẳẵặ',
  'b': 'ḃḅḇ',
  'c': 'çćĉċčḉ',
  'd': 'ďḋḍḏḑḓ',
  'e': 'èéêëēĕėęěȅȇȩḕḗḙḛḝẹẻẽếềểễệ',
  'f': 'ḟ',
  'g': 'ĝğġģǧǵḡ',
  'h': 'ĥȟḣḥḧḩḫẖ',
  'i': 'ìíîïĩīĭįǐȉȋḭḯỉị',
  'j': 'ĵǰ',
  'k': 'ķǩḱḳḵ',
  'l': 'ĺļľḷḹḻḽ',
  'm': 'ḿṁṃ',
  'n': 'ñńņňǹṅṇṉṋ',
  'o': 'òóôõöōŏőơǒǫǭȍȏȫȭȯȱṍṏṑṓọỏốồổỗộớờởỡợ',
  'p': 'ṕṗ',
  'r': 'ŕŗřȑȓṙṛṝṟ',
  's': 'śŝşšșṡṣṥṧṩ',
  't': 'ţťțṫṭṯṱẗ',
  'u': 'ùúûüũūŭůűųưǔǖǘǚǜȕȗṳṵṷṹṻụủứừửữự',
  'v': 'ṽṿ',
  'w': 'ŵẁẃẅẇẉẘ',
  'x': 'ẋẍ',
  'y': 'ýÿŷȳẏẙỳỵỷỹ',
  'z': 'źżžẑẓẕ',
};

/// Letters that are not an accented form of another one, written the way an
/// English keyboard would. Lower case only: text is lower-cased first.
const _special = <String, String>{
  'ß': 'ss',
  'æ': 'ae',
  'œ': 'oe',
  'ø': 'o',
  'đ': 'd',
  'ð': 'd',
  'þ': 'th',
  'ł': 'l',
  'ı': 'i',
  'ĳ': 'ij',
};

final Map<int, String> _folds = () {
  final m = <int, String>{};
  _accented.forEach((base, forms) {
    for (final r in forms.runes) {
      m[r] = base;
    }
  });
  _special.forEach((from, to) => m[from.runes.first] = to);
  return m;
}();

final RegExp _wordChar = RegExp(r'[\p{L}\p{N}\p{M}]', unicode: true);

/// Characters that are not seen: direction and joining marks, variation
/// selectors (they turn a symbol into an emoji), the soft hyphen, the byte
/// order mark, tag characters, and the combining accents that a decomposed
/// letter carries.
bool _hidden(int r) =>
    r == 0xAD ||
    r == 0x34F ||
    r == 0x61C ||
    r == 0x115F ||
    r == 0x1160 ||
    r == 0x17B4 ||
    r == 0x17B5 ||
    r == 0x3164 ||
    r == 0xFEFF ||
    r == 0xFFA0 ||
    (r >= 0x300 && r <= 0x36F) ||
    (r >= 0x180B && r <= 0x180F) ||
    (r >= 0x1AB0 && r <= 0x1AFF) ||
    (r >= 0x1DC0 && r <= 0x1DFF) ||
    (r >= 0x200B && r <= 0x200F) ||
    (r >= 0x202A && r <= 0x202E) ||
    (r >= 0x2060 && r <= 0x206F) ||
    (r >= 0x20D0 && r <= 0x20FF) ||
    (r >= 0xFE00 && r <= 0xFE0F) ||
    (r >= 0xFE20 && r <= 0xFE2F) ||
    (r >= 0xFFF9 && r <= 0xFFFB) ||
    (r >= 0xE0000 && r <= 0xE0FFF);

bool _space(int r) =>
    r == 0x85 ||
    r == 0xA0 ||
    r == 0x1680 ||
    (r >= 0x2000 && r <= 0x200A) ||
    r == 0x2028 ||
    r == 0x2029 ||
    r == 0x202F ||
    r == 0x205F ||
    r == 0x3000;

/// Apostrophes, straight and curly, which are dropped without a space so that
/// "O'Brien" is "obrien" and "Mum's" is "mums".
bool _apostrophe(int r) =>
    r == 0x27 ||
    r == 0x60 ||
    r == 0xB4 ||
    r == 0x2BC ||
    r == 0x2018 ||
    r == 0x2019 ||
    r == 0x201B ||
    r == 0x2032;

/// The plain lower case ASCII letter or digit that [r] is a styled form of, as
/// a code point, or -1. Two families are folded:
///
///  * Full width letters and digits (U+FF21 to U+FF3A, U+FF41 to U+FF5A,
///    U+FF10 to U+FF19), as an East Asian keyboard types them.
///  * The Mathematical Alphanumeric Symbols (U+1D400 to U+1D7FF), the "bold",
///    "script" and other fancy letters that a contact name is sometimes
///    saved in. The letter styles (U+1D400 to U+1D6A3) are 52 code points each,
///    26 capitals and then 26 small, so a letter is found by its place in its
///    style's run. The reserved holes in those runs are not special: a code
///    point that no one has assigned does not appear in text. The Greek
///    mathematical letters are not Latin and are left alone.
int _plainAscii(int r) {
  if (r >= 0xFF21 && r <= 0xFF3A) return 0x61 + r - 0xFF21;
  if (r >= 0xFF41 && r <= 0xFF5A) return 0x61 + r - 0xFF41;
  if (r >= 0xFF10 && r <= 0xFF19) return 0x30 + r - 0xFF10;
  if (r >= 0x1D400 && r <= 0x1D6A3) return 0x61 + (r - 0x1D400) % 26;
  if (r == 0x1D6A4) return 0x69; // dotless i
  if (r == 0x1D6A5) return 0x6A; // dotless j
  if (r >= 0x1D7CE && r <= 0x1D7FF) return 0x30 + (r - 0x1D7CE) % 10;
  return -1;
}

/// [input] as a folded text. See the library comment.
String foldText(String input) {
  final out = StringBuffer();
  var space = false;
  var wrote = false;

  void word(String piece) {
    if (space && wrote) out.write(' ');
    space = false;
    wrote = true;
    out.write(piece);
  }

  for (final r in input.runes) {
    if (r < 0x80) {
      if ((r >= 0x61 && r <= 0x7A) || (r >= 0x30 && r <= 0x39)) {
        word(String.fromCharCode(r));
      } else if (r >= 0x41 && r <= 0x5A) {
        word(String.fromCharCode(r + 0x20));
      } else if (r == 0x20 || (r >= 0x09 && r <= 0x0D)) {
        space = true;
      } else if (_apostrophe(r) || r < 0x20 || r == 0x7F) {
        // dropped
      } else if (r == 0x26) {
        space = true;
        word('and');
        space = true;
      } else {
        space = true;
      }
      continue;
    }
    if (_hidden(r) || (r >= 0x80 && r <= 0x9F && r != 0x85)) continue;
    if (_space(r)) {
      space = true;
      continue;
    }
    if (_apostrophe(r)) continue;
    final plain = _plainAscii(r);
    if (plain >= 0) {
      word(String.fromCharCode(plain));
      continue;
    }
    final lower = String.fromCharCode(r).toLowerCase();
    var any = false;
    for (final lr in lower.runes) {
      if (_hidden(lr)) continue;
      final fold = _folds[lr];
      if (fold != null) {
        word(fold);
        any = true;
      } else {
        final ch = String.fromCharCode(lr);
        if (_wordChar.hasMatch(ch)) {
          word(ch);
          any = true;
        }
      }
    }
    if (!any) space = true;
  }
  return out.toString();
}

/// The words of [input], folded. Empty when nothing is left.
List<String> foldWords(String input) {
  final f = foldText(input);
  return f.isEmpty ? const [] : f.split(' ');
}
