import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/fold.dart';

/// [ascii] with every printable ASCII character written full width (U+FF01
/// to U+FF5E). The space stays a plain space. Built from numbers, not typed.
String wide(String ascii) => String.fromCharCodes(
  ascii.runes.map((r) => r > 0x20 && r < 0x7F ? r + 0xFEE0 : r),
);

/// [ascii] letters in one Mathematical Alphanumeric style, given the code
/// points of that style's capital A and small a.
String styled(String ascii, int capitalA, int smallA) => String.fromCharCodes(
  ascii.runes.map(
    (r) => r >= 0x41 && r <= 0x5A
        ? capitalA + r - 0x41
        : r >= 0x61 && r <= 0x7A
        ? smallA + r - 0x61
        : r,
  ),
);

void main() {
  group('foldText', () {
    test('lower-cases and collapses spaces', () {
      expect(foldText('  Dan   SMITH '), 'dan smith');
      expect(foldText('Dan\tSmith\n'), 'dan smith');
      expect(foldText(''), '');
      expect(foldText('   '), '');
    });

    test('folds accents on composed letters', () {
      expect(foldText('José'), 'jose');
      expect(foldText('Zoë'), 'zoe');
      expect(foldText('Renée Côté'), 'renee cote');
      expect(foldText('Łukasz'), 'lukasz');
      expect(foldText('Øystein'), 'oystein');
      expect(foldText('Bjørk'), 'bjork');
      expect(foldText('Straße'), 'strasse');
      expect(foldText('Ænima'), 'aenima');
      expect(foldText('Đorđe'), 'dorde');
      expect(foldText('Çağlar'), 'caglar');
    });

    test('composed and decomposed accents fold alike', () {
      expect(foldText('Jose\u0301'), 'jose');
      expect(foldText('Jose\u0301'), foldText('José'));
      expect(foldText('Zoe\u0308'), foldText('Zoë'));
      expect(foldText('Nin\u0303o'), 'nino');
      expect(foldText('Nin\u0303o'), foldText('Niño'));
    });

    test('dotless i and dotted capital I fold to plain i', () {
      expect(foldText('Işık'), 'isik');
      expect(foldText('İpek'), 'ipek');
    });

    test('drops apostrophes, straight and curly, without splitting', () {
      expect(foldText("O'Brien"), 'obrien');
      expect(foldText('O’Brien'), 'obrien');
      expect(foldText('D‘Arcy'), 'darcy');
      expect(foldText("Mum's"), 'mums');
    });

    test('other punctuation separates words', () {
      expect(foldText('Jean-Luc'), 'jean luc');
      expect(foldText('Smith, Dan'), 'smith dan');
      expect(foldText('Dr. Patel'), 'dr patel');
      expect(foldText('Dan (work)'), 'dan work');
      expect(foldText('Dan_Smith'), 'dan smith');
    });

    test('an ampersand reads as and', () {
      expect(foldText('Tom & Jerry'), 'tom and jerry');
      expect(foldText('Tom&Jerry'), 'tom and jerry');
    });

    test('drops emoji', () {
      expect(foldText('Mum ❤'), 'mum');
      expect(foldText('Mum ❤\uFE0F'), 'mum');
      expect(foldText('\u{1F469} Mum \u{1F338}'), 'mum');
      expect(foldText('Dad\u{1F468}\u200D\u{1F469}\u200D\u{1F467}'), 'dad');
      expect(foldText('\u{1F1E6}\u{1F1FA} Dan'), 'dan');
      expect(foldText('Dan\u{1F44D}\u{1F3FD}'), 'dan');
      expect(foldText('\u{1F48D} Alex Moon \u{1F48D}'), 'alex moon');
    });

    test('emoji only is empty', () {
      expect(foldText('❤\uFE0F'), '');
      expect(foldText('\u{1F600}\u{1F601}'), '');
    });

    test('drops invisible and direction characters without splitting', () {
      expect(foldText('Mu\u200Bm'), 'mum');
      expect(foldText('\u200Edan\u200F'), 'dan');
      expect(foldText('\u202ADan\u202C'), 'dan');
      expect(foldText('\u2066Dan\u2069'), 'dan');
      expect(foldText('\uFEFFDan'), 'dan');
      expect(foldText('Da\u00ADn'), 'dan');
      expect(foldText('D\u2060an'), 'dan');
      expect(foldText('Dan\u200D'), 'dan');
      expect(foldText('Da\u200Cn'), 'dan');
      expect(foldText('Dan\u061C Smith'), 'dan smith');
    });

    test('no-break and wide spaces are spaces', () {
      expect(foldText('Dan\u00A0Smith'), 'dan smith');
      expect(foldText('Dan\u3000Smith'), 'dan smith');
      expect(foldText('Dan\u2003Smith'), 'dan smith');
      expect(foldText('Dan\u202FSmith'), 'dan smith');
    });

    test('keeps digits and letters of other scripts whole', () {
      expect(foldText('Dan 2'), 'dan 2');
      expect(foldText('Flat 4B'), 'flat 4b');
      expect(foldText('அம்மா'), 'அம்மா');
      expect(foldText('محمد'), 'محمد');
    });

    test('full width letters and digits fold to plain ones', () {
      expect(foldText(wide('MUM')), 'mum');
      expect(foldText(wide('mum')), 'mum');
      expect(foldText(wide('Dan Smith 2')), 'dan smith 2');
      expect(
        foldText(wide('ABCDEFGHIJKLMNOPQRSTUVWXYZ')),
        'abcdefghijklmnopqrstuvwxyz',
      );
      expect(foldText(wide('0123456789')), '0123456789');
      expect(foldText('${wide('Mum')} ❤'), 'mum');
    });

    test('mathematical letters of every style fold to plain ones', () {
      // The 13 styles of letters in U+1D400 to U+1D6A3 (bold, italic, script,
      // fraktur, double-struck, sans-serif, monospace and their mixes) are 52
      // letters each: 26 capitals, then 26 small.
      for (var style = 0; style < 13; style++) {
        final capital = 0x1D400 + 52 * style;
        final said = styled('Mum Smith', capital, capital + 26);
        expect(said, isNot('Mum Smith'), reason: 'style $style');
        expect(foldText(said), 'mum smith', reason: 'style $style');
        expect(
          foldText(
            styled(
              'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz',
              capital,
              capital + 26,
            ),
          ),
          'abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz',
          reason: 'style $style',
        );
      }
    });

    test('a mathematical script MUM is mum', () {
      // Bold script: capital A is U+1D4D0, small a is U+1D4EA.
      expect(foldText(styled('MUM', 0x1D4D0, 0x1D4EA)), 'mum');
      expect(foldText(styled('Mum', 0x1D4D0, 0x1D4EA)), 'mum');
      expect(foldText('${styled('Mum', 0x1D4D0, 0x1D4EA)} ❤'), 'mum');
    });

    test('mathematical digits fold to plain digits', () {
      // Bold, double-struck, sans-serif, sans-serif bold and monospace.
      for (final zero in [0x1D7CE, 0x1D7D8, 0x1D7E2, 0x1D7EC, 0x1D7F6]) {
        final digits = String.fromCharCodes([
          for (var d = 0; d < 10; d++) zero + d,
        ]);
        expect(foldText(digits), '0123456789', reason: 'from $zero');
      }
    });

    test('the dotless mathematical i and j are plain letters', () {
      expect(foldText(String.fromCharCodes([0x1D6A4, 0x1D6A5])), 'ij');
    });

    test('the Greek mathematical letters are left alone, not made Latin', () {
      final alpha = String.fromCharCode(0x1D6A8);
      expect(foldText(alpha), isNotEmpty);
      expect(foldText(alpha), isNot(matches(RegExp(r'^[a-z0-9]+$'))));
    });

    test('is idempotent', () {
      for (final s in [
        wide('Dan Smith 2'),
        styled('Mum', 0x1D4D0, 0x1D4EA),
        'José O’Brien ❤',
        'Straße & Co',
        '  Mu\u200Bm  ',
        'Dan\u00A0Smith (work)',
      ]) {
        final once = foldText(s);
        expect(foldText(once), once);
      }
    });
  });

  group('foldWords', () {
    test('splits the folded text into words', () {
      expect(foldWords('Dan  O’Brien-Smith'), ['dan', 'obrien', 'smith']);
    });

    test('is empty when nothing is left', () {
      expect(foldWords(''), isEmpty);
      expect(foldWords(' ❤\uFE0F '), isEmpty);
      expect(foldWords('...'), isEmpty);
    });
  });
}
