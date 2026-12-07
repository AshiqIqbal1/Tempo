/// Cleaning a contact's number before it is shown or handed to the phone's
/// dialer, and saying whether it is an international call.
///
/// What reaches the dialer is only digits and a leading plus, so that the
/// number can never carry a phone code: `*` and `#` start phone menus and
/// codes (USSD and MMI), `,` and `;` are a pause and a wait, and letters are
/// pauses, waits and extensions. A number with any of them, or with the full
/// width and Arabic look-alikes of the four symbols, is refused, not cleaned,
/// since what the person saved is not what the dialer would do.
///
/// A number is dialled as it was saved. A `00` prefix is not rewritten to a
/// plus: `00` is only one country's way out (Australia dials `0011`, the
/// United States `011`), so the digits go to the phone's own dialer as they
/// are. A number saved with `00` and a country code still counts as written
/// with a country code, for the international flag and for comparing numbers.
library;

/// Why a number is not dialled.
enum NumberProblem {
  /// It has a character the phone treats as a code: `*`, `#`, `,`, `;` (also
  /// as full width or Arabic symbols), or a letter (a pause, a wait, an
  /// extension, or a vanity number).
  codes,

  /// It is not a number the app can read: no digits, too short, too long, a
  /// plus in the wrong place, a symbol that is not a separator, or two numbers
  /// in one field ("5551234 / 5551235").
  unreadable,
}

/// The answer for one number: [DialableNumber] or [RefusedNumber].
sealed class NumberCheck {
  const NumberCheck();
}

/// A number the app may hand to the dialer.
final class DialableNumber extends NumberCheck {
  const DialableNumber({
    required this.dial,
    required this.international,
    required this.key,
  });

  /// Only digits and a leading plus: what goes to the dialer. It is the number
  /// as it was saved: one saved without a country code stays that way, so the
  /// phone dials it at home, and one saved with `00` keeps its `00`.
  final String dial;

  /// Whether the call is to another country than the phone's home. With no
  /// known home, any number written with a country code (a plus, or `00`)
  /// counts. A number that starts `011` or `010` is not guessed at.
  final bool international;

  /// Two numbers that are the same one have the same key, whether written
  /// with the country code or without, and however they are spaced. It holds
  /// only digits and is for comparing, not for dialling.
  final String key;

  // Not the number: a stray print of this must not write it down.
  @override
  String toString() => 'DialableNumber';
}

/// A number the app does not dial, and why.
final class RefusedNumber extends NumberCheck {
  const RefusedNumber(this.problem);

  final NumberProblem problem;

  @override
  String toString() => 'RefusedNumber($problem)';
}

/// The code of each script's digit zero, for numbers saved in Arabic-Indic,
/// Persian, Devanagari, Bengali, Gurmukhi, Gujarati, Oriya, Tamil, Telugu,
/// Kannada, Malayalam, Thai or full width digits.
const _zeros = <int>[
  0x0660,
  0x06F0,
  0x0966,
  0x09E6,
  0x0A66,
  0x0AE6,
  0x0B66,
  0x0BE6,
  0x0C66,
  0x0CE6,
  0x0D66,
  0x0E50,
  0xFF10,
];

/// The value of [r] as a digit, or -1.
int _digit(int r) {
  if (r >= 0x30 && r <= 0x39) return r - 0x30;
  for (final z in _zeros) {
    if (r >= z && r <= z + 9) return r - z;
  }
  return -1;
}

final RegExp _letter = RegExp(r'\p{L}', unicode: true);
final RegExp _optionalZero = RegExp(r'\(\s*0\s*\)');

/// A slash with a space on both sides: two numbers written in one field.
final RegExp _spacedSlash = RegExp(r'\s/\s');

/// The fewest digits that make a number of their own.
const _wholeNumber = 7;

int _digitCount(String text) => text.runes.where((r) => _digit(r) >= 0).length;

/// Whether a slash in [text] has a whole number on both sides of it:
/// "5551234/5551235" is two numbers written in one field.
bool _twoAroundSlash(String text) {
  for (var at = text.indexOf('/'); at >= 0; at = text.indexOf('/', at + 1)) {
    if (_digitCount(text.substring(0, at)) >= _wholeNumber &&
        _digitCount(text.substring(at + 1)) >= _wholeNumber) {
      return true;
    }
  }
  return false;
}

/// The symbols that start a phone code or a pause: `*`, `#`, `,`, `;`, and the
/// full width and Arabic forms of them (full width star, hash, comma and
/// semicolon, the Arabic five-pointed star, comma and semicolon).
bool _codeSymbol(int r) =>
    r == 0x2A ||
    r == 0x23 ||
    r == 0x2C ||
    r == 0x3B ||
    r == 0xFF0A ||
    r == 0xFF03 ||
    r == 0xFF0C ||
    r == 0xFF1B ||
    r == 0x066D ||
    r == 0x060C ||
    r == 0x061B;

bool _hiddenInNumber(int r) =>
    r == 0xAD ||
    r == 0xFEFF ||
    (r >= 0x200B && r <= 0x200F) ||
    (r >= 0x202A && r <= 0x202E) ||
    (r >= 0x2060 && r <= 0x206F) ||
    (r >= 0xFE00 && r <= 0xFE0F);

bool _separator(int r) =>
    r == 0x20 ||
    (r >= 0x09 && r <= 0x0D) ||
    r == 0x2D || // hyphen-minus
    r == 0x2E || // dot
    r == 0x28 || // (
    r == 0x29 || // )
    r == 0x2F || // slash
    r == 0x85 ||
    r == 0xA0 ||
    r == 0x1680 ||
    (r >= 0x2000 && r <= 0x200A) ||
    (r >= 0x2010 && r <= 0x2015) || // hyphens and dashes
    r == 0x2028 ||
    r == 0x2029 ||
    r == 0x202F ||
    r == 0x205F ||
    r == 0x2212 || // minus sign
    r == 0x3000;

/// [raw] with the invisible characters taken out.
String _visible(String raw) =>
    String.fromCharCodes(raw.runes.where((r) => !_hiddenInNumber(r)));

/// The home country calling code as digits, or null when it is not one.
String? _home(String? code) {
  if (code == null) return null;
  var c = code.trim();
  if (c.startsWith('+')) c = c.substring(1);
  return RegExp(r'^[1-9][0-9]{0,2}$').hasMatch(c) ? c : null;
}

String _withoutLeadingZero(String digits) =>
    digits.startsWith('0') ? digits.substring(1) : digits;

/// Checks [raw], a number as a contact has it, and cleans it.
///
/// [homeCountryCode] is the phone's home country calling code as digits
/// ("61" for Australia, "44" for the United Kingdom), used only to say whether
/// the call is international and to compare two numbers. Anything that is not
/// one to three digits counts as unknown.
NumberCheck checkNumber(String raw, {String? homeCountryCode}) {
  var text = _visible(raw).trim();
  // "+44 (0)20 ..." and "0044 (0)20 ...": the zero in brackets is not dialled
  // from abroad.
  if (text.startsWith('+') || text.startsWith('00')) {
    text = text.replaceFirst(_optionalZero, '');
  }

  final digits = StringBuffer();
  var plus = false;
  var unreadable = _spacedSlash.hasMatch(text) || _twoAroundSlash(text);
  for (final r in text.runes) {
    final d = _digit(r);
    if (d >= 0) {
      digits.write(d);
    } else if (r == 0x2B) {
      if (digits.isNotEmpty || plus) {
        unreadable = true;
      }
      plus = true;
    } else if (_codeSymbol(r)) {
      return const RefusedNumber(NumberProblem.codes);
    } else if (_letter.hasMatch(String.fromCharCode(r))) {
      return const RefusedNumber(NumberProblem.codes);
    } else if (!_separator(r)) {
      unreadable = true;
    }
  }
  if (unreadable) return const RefusedNumber(NumberProblem.unreadable);

  final d = digits.toString();
  final home = _home(homeCountryCode);

  // Written with a country code: a plus, or 00 and then the code (0061 400 000
  // 000). Seven digits at least, and the third not a zero, so that 000 and
  // 0000000 are not taken for one. Only the flag and the key read it so: the
  // dialled digits stay as saved.
  final zeroZero = !plus && d.length >= 7 && d.startsWith('00') && d[2] != '0';
  if (plus || zeroZero) {
    // The code and number after the plus or the 00: at most 15 digits.
    final code = zeroZero ? d.substring(2) : d;
    if (code.startsWith('0') || code.length < 5 || code.length > 15) {
      return const RefusedNumber(NumberProblem.unreadable);
    }
    final domestic = home != null && code.startsWith(home);
    final key = domestic
        ? _withoutLeadingZero(code.substring(home.length))
        : code;
    return DialableNumber(
      dial: plus ? '+$d' : d,
      international: !domestic,
      key: key,
    );
  }

  // Any other number without a plus: at most 15 digits. A longer run is more
  // likely two numbers run together than one number.
  if (d.length < 3 || d.length > 15) {
    return const RefusedNumber(NumberProblem.unreadable);
  }
  return DialableNumber(
    dial: d,
    international: false,
    key: _withoutLeadingZero(d),
  );
}
