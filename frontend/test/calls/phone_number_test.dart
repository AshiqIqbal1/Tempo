import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/phone_number.dart';

DialableNumber ok(String raw, {String? home}) {
  final r = checkNumber(raw, homeCountryCode: home);
  expect(r, isA<DialableNumber>(), reason: 'expected "$raw" to be dialable');
  return r as DialableNumber;
}

NumberProblem refused(String raw, {String? home}) {
  final r = checkNumber(raw, homeCountryCode: home);
  expect(r, isA<RefusedNumber>(), reason: 'expected "$raw" to be refused');
  return (r as RefusedNumber).problem;
}

void main() {
  group('the number handed to the dialer is only digits and a leading +', () {
    test('spaces are dropped', () {
      expect(ok('+61 400 000 000').dial, '+61400000000');
      expect(ok('0400 000 000').dial, '0400000000');
      expect(ok('  0400 000 000  ').dial, '0400000000');
    });

    test('brackets, hyphens, dots and slashes are dropped', () {
      expect(ok('(02) 5550-0123').dial, '0255500123');
      expect(ok('02.5550.0123').dial, '0255500123');
      expect(ok('02/5550/0123').dial, '0255500123');
      expect(ok('+1 (555) 010-0100').dial, '+15550100100');
    });

    test('the zero in brackets after a country code is dropped', () {
      expect(ok('+44 (0)20 7946 0000').dial, '+442079460000');
      expect(ok('+44(0)2079460000').dial, '+442079460000');
    });

    test('a 00 prefix is dialled as saved, never rewritten to a plus', () {
      // 00 is only one country's way out. The phone's own dialer knows what
      // the number needs, so the digits go through as they were saved.
      expect(ok('0061 400 000 000').dial, '0061400000000');
      expect(ok('00 44 20 7946 0000').dial, '00442079460000');
      expect(ok('0061 400 000 000', home: '61').dial, '0061400000000');
      expect(ok('0061 400 000 000', home: '44').dial, '0061400000000');
    });

    test('a number that starts 0011, 011 or 010 is dialled as saved', () {
      // 0011 44 is Australia's way to the United Kingdom, not +11 44.
      expect(ok('0011 44 20 7946 0958', home: '61').dial, '0011442079460958');
      expect(ok('011 44 20 7946 0958', home: '61').dial, '011442079460958');
      expect(ok('010 44 20 7946 0958', home: '61').dial, '010442079460958');
    });

    test('the zero in brackets after a 00 country code is dropped', () {
      expect(ok('0044 (0)20 7946 0000').dial, '00442079460000');
      expect(ok('00 44 (0) 20 7946 0000').dial, '00442079460000');
      expect(ok('0044(0)2079460000', home: '44').dial, '00442079460000');
      // Without a 00 or a plus in front, a (0) is part of what was saved.
      expect(ok('020 (0) 7946 0000').dial, '020079460000');
    });

    test('invisible and direction characters are dropped', () {
      expect(ok('\u202A+61 400 000 000\u202C').dial, '+61400000000');
      expect(ok('+61\u200E 400\u200B 000 000').dial, '+61400000000');
      expect(ok('0400\u00A0000\u00A0000').dial, '0400000000');
      expect(ok('0400\u2011000\u2013000').dial, '0400000000');
      expect(ok('\uFEFF0400 000 000').dial, '0400000000');
    });

    test('digits of other scripts become ASCII digits', () {
      expect(ok('٠٤٠٠ ٠٠٠ ٠٠٠').dial, '0400000000');
      expect(ok('۰۴۰۰۰۰۰۰۰۰').dial, '0400000000');
      expect(ok('०४००००००००').dial, '0400000000');
      expect(ok('௦௪௦௦௦௦௦௦௦௦').dial, '0400000000');
      expect(ok('０４００００００００').dial, '0400000000');
      expect(ok('+٦١ ٤٠٠ ٠٠٠ ٠٠٠').dial, '+61400000000');
    });

    test('a short number is allowed (a contact can hold one)', () {
      expect(ok('112').dial, '112');
      expect(ok('000').dial, '000');
    });

    test('a slash inside a number is a separator', () {
      expect(ok('02/5550/0123').dial, '0255500123');
      expect(ok('02 /5550/ 0123').dial, '0255500123');
      expect(ok('(02)/5550-0123').dial, '0255500123');
    });

    test('a number without a plus may have up to 15 digits', () {
      expect(ok('123456789012345').dial, '123456789012345');
      expect(ok('0061 4000 0000 000').dial, '006140000000000');
    });

    test('a 00 number may have the 00 and then up to 15 digits', () {
      // 0011 and then a United Kingdom number is 16 digits.
      expect(ok('0011 44 20 7946 0958', home: '61').dial, '0011442079460958');
      expect(ok('00123456789012345').dial, '00123456789012345');
    });
  });

  group('refused: characters the phone treats as codes (AC17, P5)', () {
    test('star and hash', () {
      expect(refused('*21*0400000000#'), NumberProblem.codes);
      expect(refused('#31#0400000000'), NumberProblem.codes);
      expect(refused('*#06#'), NumberProblem.codes);
      expect(refused('0400000000#'), NumberProblem.codes);
      expect(refused('*0400000000'), NumberProblem.codes);
    });

    test('comma and semicolon', () {
      expect(refused('0400000000,1234'), NumberProblem.codes);
      expect(refused('0400000000;1234'), NumberProblem.codes);
      expect(refused('+61400000000,,,1'), NumberProblem.codes);
    });

    test('the full width and Arabic look-alikes of these are codes too', () {
      // Built from numbers: full width star U+FF0A and hash U+FF03, Arabic
      // five-pointed star U+066D, Arabic comma U+060C and semicolon U+061B,
      // full width comma U+FF0C and semicolon U+FF1B.
      String c(int r) => String.fromCharCode(r);
      expect(
        refused('${c(0xFF0A)}21${c(0xFF0A)}0400000000${c(0xFF03)}'),
        NumberProblem.codes,
      );
      expect(
        refused('${c(0xFF03)}31${c(0xFF03)}0400000000'),
        NumberProblem.codes,
      );
      expect(
        refused('${c(0x066D)}21${c(0x066D)}0400000000'),
        NumberProblem.codes,
      );
      expect(refused('0400${c(0x060C)}000000'), NumberProblem.codes);
      expect(refused('0400${c(0x061B)}000000'), NumberProblem.codes);
      expect(refused('0400000000${c(0xFF0C)}1234'), NumberProblem.codes);
      expect(refused('0400000000${c(0xFF1B)}1234'), NumberProblem.codes);
      expect(
        refused('+61400000000${c(0xFF0C)}${c(0xFF0C)}1'),
        NumberProblem.codes,
      );
    });

    test('a star that is not a phone star is still only unreadable', () {
      // The asterisk operator is not a code: the number is just not readable.
      expect(
        refused('04${String.fromCharCode(0x2217)}000000'),
        NumberProblem.unreadable,
      );
    });

    test('pause, wait and extension letters', () {
      expect(refused('0400000000p123'), NumberProblem.codes);
      expect(refused('0400 000 000 w5'), NumberProblem.codes);
      expect(refused('0400 000 000 x22'), NumberProblem.codes);
      expect(refused('+61400000000 ext 12'), NumberProblem.codes);
      expect(refused('1-800-FLOWERS'), NumberProblem.codes);
      expect(refused('abc'), NumberProblem.codes);
    });

    test('a code is refused even when a good number is around it', () {
      expect(refused('+61 400 000 000 *67'), NumberProblem.codes);
    });
  });

  group('refused: not a number the app can read', () {
    test('nothing, or no digits', () {
      expect(refused(''), NumberProblem.unreadable);
      expect(refused('   '), NumberProblem.unreadable);
      expect(refused('---'), NumberProblem.unreadable);
      expect(refused('()'), NumberProblem.unreadable);
      expect(refused('+'), NumberProblem.unreadable);
    });

    test('too short and too long', () {
      expect(refused('12'), NumberProblem.unreadable);
      expect(refused('1'), NumberProblem.unreadable);
      expect(refused('+61 4'), NumberProblem.unreadable);
      expect(refused('1234567890123456789'), NumberProblem.unreadable);
      expect(refused('+1234567890123456'), NumberProblem.unreadable);
    });

    test('a number without a plus is at most 15 digits', () {
      expect(refused('1234567890123456'), NumberProblem.unreadable);
      expect(refused('12345678901234567'), NumberProblem.unreadable);
      // Not a 00 country code: the third digit is a zero.
      expect(refused('0004567890123456'), NumberProblem.unreadable);
    });

    test('a 00 number with more than 15 digits after the 00 is too long', () {
      expect(refused('001234567890123456'), NumberProblem.unreadable);
      expect(refused('0061 400 000 000 400 000 001'), NumberProblem.unreadable);
    });

    test('two numbers in one field are not one number', () {
      expect(refused('5551234 / 5551235'), NumberProblem.unreadable);
      expect(refused('5551234/5551235'), NumberProblem.unreadable);
      expect(refused('0255500123/0255500124'), NumberProblem.unreadable);
      expect(refused('555-1234 / 555-5678'), NumberProblem.unreadable);
      expect(refused('02 9999 9999 / 12'), NumberProblem.unreadable);
      expect(refused('5551234\t/\t5551235'), NumberProblem.unreadable);
      expect(
        refused('+61 400 000 000 / 400 000 001'),
        NumberProblem.unreadable,
      );
    });

    test('a code still wins over two numbers in one field', () {
      expect(refused('5551234 / 5551235 *67'), NumberProblem.codes);
    });

    test('a plus that is not at the start, or twice', () {
      expect(refused('0400+000000'), NumberProblem.unreadable);
      expect(refused('++61400000000'), NumberProblem.unreadable);
      expect(refused('+0061400000000'), NumberProblem.unreadable);
      expect(refused('+61 400 000 000+'), NumberProblem.unreadable);
    });

    test('a symbol that is not a separator', () {
      expect(refused('04 00 ☎ 000'), NumberProblem.unreadable);
      expect(refused('0400 000 000 \u{1F4DE}'), NumberProblem.unreadable);
    });
  });

  group('international flag (AC18)', () {
    test('a number with the home country code is not international', () {
      expect(ok('+61 400 000 000', home: '61').international, isFalse);
      expect(ok('0061 400 000 000', home: '61').international, isFalse);
    });

    test('a number with another country code is international', () {
      expect(ok('+44 20 7946 0000', home: '61').international, isTrue);
      expect(ok('0044 20 7946 0000', home: '61').international, isTrue);
      expect(ok('+61 400 000 000', home: '44').international, isTrue);
      expect(ok('+1 555 010 0100', home: '61').international, isTrue);
    });

    test(
      'a 00 prefix counts as a country code for the flag, not for dialling',
      () {
        expect(ok('0061 400 000 000', home: '61').dial, '0061400000000');
        expect(ok('0061 400 000 000', home: '61').international, isFalse);
        expect(ok('0061 400 000 000', home: '44').international, isTrue);
        // With no home known, a number written with a country code is flagged.
        expect(ok('0061 400 000 000').international, isTrue);
        expect(ok('0061 400 000 000', home: 'AU').international, isTrue);
      },
    );

    test('0011 is flagged international and is not read as +11', () {
      final n = ok('0011 44 20 7946 0958', home: '61');
      expect(n.dial, '0011442079460958');
      expect(n.international, isTrue);
    });

    test('011 and 010 are not guessed at', () {
      expect(ok('011 44 20 7946 0958', home: '61').international, isFalse);
      expect(ok('010 44 20 7946 0958', home: '61').international, isFalse);
    });

    test('a short number or 000 is not a country code', () {
      expect(ok('000').international, isFalse);
      expect(ok('000', home: '61').international, isFalse);
      expect(ok('001234').international, isFalse);
      // Seven digits, but the third is a zero: not a 00 country code.
      expect(ok('0004567', home: '61').international, isFalse);
      expect(ok('0000000000').international, isFalse);
    });

    test('a national number is never international', () {
      expect(ok('0400 000 000', home: '61').international, isFalse);
      expect(ok('(02) 5550 0123', home: '61').international, isFalse);
      expect(ok('0400 000 000').international, isFalse);
      expect(ok('112', home: '61').international, isFalse);
    });

    test(
      'with no home region a number written with a country code is flagged',
      () {
        expect(ok('+61 400 000 000').international, isTrue);
        expect(ok('+61 400 000 000', home: null).international, isTrue);
      },
    );

    test('a home code that is not 1 to 3 digits counts as unknown', () {
      expect(ok('+61 400 000 000', home: '').international, isTrue);
      expect(ok('+61 400 000 000', home: 'AU').international, isTrue);
      expect(ok('+61 400 000 000', home: '+61').international, isFalse);
      expect(ok('+61 400 000 000', home: '6100').international, isTrue);
    });

    test(
      'the country code is read whole, not as a prefix of something else',
      () {
        // Home 1 (North America) against +1xxx is domestic, +61 is not.
        expect(ok('+1 555 010 0100', home: '1').international, isFalse);
        expect(ok('+61 400 000 000', home: '1').international, isTrue);
        // Home 44 must not swallow +441... only because it starts with 4.
        expect(ok('+49 30 1234567', home: '44').international, isTrue);
      },
    );
  });

  group('number key (the same number written two ways counts once)', () {
    test('national and international forms meet when the home is known', () {
      expect(
        ok('+61 400 000 000', home: '61').key,
        ok('0400 000 000', home: '61').key,
      );
      expect(
        ok('0061 400 000 000', home: '61').key,
        ok('0400 000 000', home: '61').key,
      );
    });

    test('a 00 prefix is the same number as the plus and national forms', () {
      final national = ok('0400 000 000', home: '61').key;
      expect(ok('0061 400 000 000', home: '61').key, national);
      expect(ok('+61 400 000 000', home: '61').key, national);
      expect(
        ok('0061 400 000 000', home: '61').key,
        ok('+61 400 000 000', home: '61').key,
      );
      // With no home known the plus and 00 forms still meet.
      expect(ok('0061 400 000 000').key, ok('+61 400 000 000').key);
    });

    test('a 00 number with another country code keeps its whole key', () {
      expect(
        ok('0044 20 7946 0000', home: '61').key,
        ok('+44 20 7946 0000', home: '61').key,
      );
      expect(
        ok('0044 20 7946 0000', home: '61').key,
        isNot(ok('020 7946 0000', home: '61').key),
      );
    });

    test('formatting does not change the key', () {
      expect(
        ok('0400 000 000', home: '61').key,
        ok('(0400) 000-000', home: '61').key,
      );
      expect(
        ok('+44 (0)20 7946 0000', home: '44').key,
        ok('020 7946 0000', home: '44').key,
      );
    });

    test('different numbers have different keys', () {
      expect(
        ok('0400 000 001', home: '61').key,
        isNot(ok('0400 000 002', home: '61').key),
      );
      expect(
        ok('+44 20 7946 0000', home: '61').key,
        isNot(ok('+61 20 7946 0000', home: '61').key),
      );
    });

    test('with no home the two forms are kept apart rather than guessed', () {
      expect(ok('+61 400 000 000').key, isNot(ok('0400 000 000').key));
    });

    test('the key never holds a plus or a separator', () {
      expect(
        ok('+44 (0)20 7946 0000', home: '61').key,
        matches(RegExp(r'^[0-9]+$')),
      );
    });
  });
}
