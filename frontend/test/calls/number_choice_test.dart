import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/call_phrase.dart';
import 'package:tempo/src/calls/contact.dart';
import 'package:tempo/src/calls/number_choice.dart';
import 'package:tempo/src/calls/phone_number.dart';

// Every name and number here is made up.

CallContact withNumbers(List<ContactPhone> numbers) =>
    CallContact(id: 'c', displayName: 'Mum', numbers: numbers);

ContactPhone phone(String number, String label, {bool primary = false}) =>
    ContactPhone(number: number, label: label, isPrimary: primary);

ChosenNumber chosen(NumberChoice c) {
  expect(c, isA<ChosenNumber>(), reason: 'expected one number, got $c');
  return c as ChosenNumber;
}

AskWhichNumber ask(NumberChoice c) {
  expect(c, isA<AskWhichNumber>(), reason: 'expected a question, got $c');
  return c as AskWhichNumber;
}

NumberChoice pick(
  List<ContactPhone> numbers, {
  NumberLabel? label,
  String? home = '61',
}) => chooseNumber(withNumbers(numbers), label: label, homeCountryCode: home);

void main() {
  group('no label said (AC8)', () {
    test('one number is the number', () {
      final c = chosen(pick([phone('0400 000 401', 'Mobile')]));
      expect(c.phone.number, '0400 000 401');
      expect(c.dial.dial, '0400000401');
      expect(c.dial.international, isFalse);
    });

    test('the primary number, when Android marks one', () {
      final c = chosen(
        pick([
          phone('0400 000 401', 'Mobile'),
          phone('02 5550 0402', 'Home', primary: true),
          phone('02 5550 0403', 'Work'),
        ]),
      );
      expect(c.phone.label, 'Home');
    });

    test('with no primary, the only mobile', () {
      final c = chosen(
        pick([
          phone('02 5550 0402', 'Home'),
          phone('0400 000 401', 'Mobile'),
          phone('02 5550 0403', 'Work'),
        ]),
      );
      expect(c.phone.label, 'Mobile');
    });

    test('with no primary and two mobiles, ask', () {
      final q = ask(
        pick([
          phone('0400 000 401', 'Mobile'),
          phone('0400 000 402', 'Mobile'),
          phone('02 5550 0403', 'Work'),
        ]),
      );
      expect(q.options, hasLength(3));
      expect(q.labelMissing, isFalse);
    });

    test('with no primary and no mobile, ask', () {
      final q = ask(
        pick([phone('02 5550 0402', 'Home'), phone('02 5550 0403', 'Work')]),
      );
      expect(q.options.map((o) => o.phone.label), ['Home', 'Work']);
    });

    test('two primaries is no primary', () {
      ask(
        pick([
          phone('02 5550 0402', 'Home', primary: true),
          phone('02 5550 0403', 'Work', primary: true),
        ]),
      );
    });

    test('Cell counts as a mobile', () {
      final c = chosen(
        pick([phone('02 5550 0402', 'Home'), phone('0400 000 401', 'Cell')]),
      );
      expect(c.phone.label, 'Cell');
    });

    test('a custom label is not a mobile', () {
      ask(pick([phone('0400 000 401', 'Gym'), phone('0400 000 402', 'Other')]));
    });
  });

  group('a label said (I7)', () {
    final all = [
      phone('0400 000 401', 'Mobile'),
      phone('02 5550 0402', 'Home'),
      phone('02 5550 0403', 'Work'),
    ];

    test('that label is used', () {
      expect(chosen(pick(all, label: NumberLabel.work)).phone.label, 'Work');
      expect(chosen(pick(all, label: NumberLabel.home)).phone.label, 'Home');
      expect(
        chosen(pick(all, label: NumberLabel.mobile)).phone.label,
        'Mobile',
      );
    });

    test('even when another is the primary', () {
      final c = chosen(
        pick([
          phone('0400 000 401', 'Mobile', primary: true),
          phone('02 5550 0403', 'Work'),
        ], label: NumberLabel.work),
      );
      expect(c.phone.label, 'Work');
    });

    test('a label the contact does not have is a question, with a note', () {
      final q = ask(
        pick([
          phone('0400 000 401', 'Mobile'),
          phone('02 5550 0402', 'Home'),
        ], label: NumberLabel.work),
      );
      expect(q.labelMissing, isTrue);
      expect(q.options, hasLength(2));
    });

    test('a label the only number does not have is still a question', () {
      final q = ask(
        pick([phone('0400 000 401', 'Mobile')], label: NumberLabel.work),
      );
      expect(q.labelMissing, isTrue);
      expect(q.options, hasLength(1));
    });

    test('two of that label ask between those two', () {
      final q = ask(
        pick([
          phone('0400 000 401', 'Mobile'),
          phone('02 5550 0403', 'Work'),
          phone('02 5550 0404', 'Work'),
        ], label: NumberLabel.work),
      );
      expect(q.options, hasLength(2));
      expect(q.labelMissing, isFalse);
    });

    test('two of that label and one is the primary', () {
      final c = chosen(
        pick([
          phone('02 5550 0403', 'Work'),
          phone('02 5550 0404', 'Work', primary: true),
        ], label: NumberLabel.work),
      );
      expect(c.phone.number, '02 5550 0404');
    });

    test('the plain label beats a longer one that contains it', () {
      final c = chosen(
        pick([
          phone('0400 000 401', 'Work Mobile'),
          phone('0400 000 402', 'Mobile'),
        ], label: NumberLabel.mobile),
      );
      expect(c.phone.number, '0400 000 402');
      final w = chosen(
        pick([
          phone('0400 000 401', 'Work Mobile'),
          phone('02 5550 0403', 'Work'),
        ], label: NumberLabel.work),
      );
      expect(w.phone.number, '02 5550 0403');
    });

    test('a longer label counts when there is no plain one', () {
      final c = chosen(
        pick([
          phone('0400 000 401', 'Work Mobile'),
          phone('02 5550 0402', 'Home'),
        ], label: NumberLabel.work),
      );
      expect(c.phone.label, 'Work Mobile');
    });

    test('labels are read like names: case and marks do not matter', () {
      final c = chosen(
        pick([
          phone('0400 000 401', 'MOBILE ❤'),
          phone('02 5550 0402', 'home'),
        ], label: NumberLabel.mobile),
      );
      expect(c.phone.number, '0400 000 401');
    });

    test('office and house are work and home', () {
      expect(
        chosen(
          pick([
            phone('0400 000 401', 'Mobile'),
            phone('02 5550 0403', 'Office'),
          ], label: NumberLabel.work),
        ).phone.label,
        'Office',
      );
      expect(
        chosen(
          pick([
            phone('0400 000 401', 'Mobile'),
            phone('02 5550 0402', 'House'),
          ], label: NumberLabel.home),
        ).phone.label,
        'House',
      );
    });
  });

  group('the same number twice counts once', () {
    test('written two ways', () {
      final c = chosen(
        pick([
          phone('+61 400 000 401', 'Mobile'),
          phone('0400 000 401', 'Other'),
        ]),
      );
      expect(c.dial.dial, '+61400000401');
    });

    test('so two entries of one mobile are not two mobiles', () {
      final c = chosen(
        pick([
          phone('0400 000 401', 'Mobile'),
          phone('(0400) 000-401', 'Mobile'),
          phone('02 5550 0402', 'Home'),
        ]),
      );
      expect(c.phone.label, 'Mobile');
    });
  });

  group('the same number under two labels keeps both (review 6)', () {
    test('asking for work finds the Work entry when Mobile came first', () {
      final all = [
        phone('0400 000 401', 'Mobile'),
        phone('+61 400 000 401', 'Work'),
      ];
      final c = chosen(pick(all, label: NumberLabel.work));
      expect(c.phone.label, 'Work');
      expect(c.dial.dial, '+61400000401');
      final m = chosen(pick(all, label: NumberLabel.mobile));
      expect(m.phone.label, 'Mobile');
    });

    test('and when Work came first', () {
      final all = [
        phone('+61 400 000 401', 'Work'),
        phone('0400 000 401', 'Mobile'),
      ];
      expect(chosen(pick(all, label: NumberLabel.work)).phone.label, 'Work');
      expect(
        chosen(pick(all, label: NumberLabel.mobile)).phone.label,
        'Mobile',
      );
    });

    test('with the same text in both entries', () {
      final all = [
        phone('0400 000 401', 'Mobile'),
        phone('0400 000 401', 'Work'),
      ];
      expect(chosen(pick(all, label: NumberLabel.work)).phone.label, 'Work');
    });

    test('among other numbers', () {
      final all = [
        phone('0400 000 401', 'Mobile'),
        phone('02 5550 0402', 'Home'),
        phone('+61 400 000 401', 'Work'),
      ];
      expect(chosen(pick(all, label: NumberLabel.work)).phone.label, 'Work');
      expect(chosen(pick(all, label: NumberLabel.home)).phone.label, 'Home');
    });

    test('with no label it is still one number', () {
      final c = chosen(
        pick([
          phone('0400 000 401', 'Mobile'),
          phone('+61 400 000 401', 'Work'),
        ]),
      );
      expect(c.dial.dial, '0400000401');
    });

    test('the option lists every label and the primary flag of the number', () {
      // Two primaries is no primary and neither is a mobile, so it asks; the
      // number that was saved twice is one option that knows both labels.
      final q = ask(
        pick([
          phone('0400 000 401', 'Other'),
          phone('+61 400 000 401', 'Work', primary: true),
          phone('02 5550 0402', 'Home', primary: true),
        ]),
      );
      expect(q.options, hasLength(2));
      final both = q.options.firstWhere((o) => o.labels.length == 2);
      expect(both.labels, ['Other', 'Work']);
      expect(both.isPrimary, isTrue);
      final one = q.options.firstWhere((o) => o.labels.length == 1);
      expect(one.labels, ['Home']);
    });

    test('a label that two numbers share asks between those two', () {
      final q = ask(
        pick([
          phone('0400 000 401', 'Mobile'),
          phone('+61 400 000 401', 'Work'),
          phone('02 5550 0403', 'Work'),
        ], label: NumberLabel.work),
      );
      expect(q.options, hasLength(2));
      expect(q.labelMissing, isFalse);
    });

    test('a primary flag on the second entry still counts', () {
      final c = chosen(
        pick([
          phone('0400 000 401', 'Mobile'),
          phone('+61 400 000 401', 'Work', primary: true),
          phone('02 5550 0402', 'Home'),
        ]),
      );
      expect(c.dial.dial, '0400000401');
    });
  });

  group('fax and pager numbers are never chosen (review 6)', () {
    test('a fax is not the work number', () {
      final q = ask(
        pick([
          phone('02 9999 0000', 'Work Fax'),
          phone('0400 000 401', 'Mobile'),
        ], label: NumberLabel.work),
      );
      expect(q.labelMissing, isTrue);
      expect(q.options, hasLength(1));
      expect(q.options.single.phone.label, 'Mobile');
    });

    test('a fax is not the home number, and a pager is not work', () {
      final home = ask(
        pick([
          phone('02 9999 0000', 'Home Fax'),
          phone('0400 000 401', 'Mobile'),
        ], label: NumberLabel.home),
      );
      expect(home.options.map((o) => o.phone.label), ['Mobile']);
      final work = ask(
        pick([
          phone('02 9999 0000', 'Work Pager'),
          phone('0400 000 401', 'Mobile'),
        ], label: NumberLabel.work),
      );
      expect(work.options.map((o) => o.phone.label), ['Mobile']);
    });

    test('a fax is not the only number, nor a number to ask about', () {
      final c = chosen(
        pick([phone('02 9999 0000', 'Fax'), phone('0400 000 401', 'Mobile')]),
      );
      expect(c.phone.label, 'Mobile');
      final q = ask(
        pick([
          phone('02 9999 0000', 'Work Fax'),
          phone('02 5550 0402', 'Home'),
          phone('02 5550 0403', 'Gym'),
        ]),
      );
      expect(q.options.map((o) => o.phone.label), ['Home', 'Gym']);
    });

    test('the fax label is read like other labels', () {
      for (final label in [
        'FAX',
        'work-fax',
        'Fax (home)',
        'Telefax',
        'Pager',
      ]) {
        final r = pick([phone('02 9999 0000', label)]);
        expect(r, isA<NoDialableNumber>(), reason: label);
      }
    });

    test('a contact with only fax and pager numbers has nothing to dial', () {
      final r = pick([
        phone('02 9999 0000', 'Work Fax'),
        phone('0400 000 401', 'Pager'),
      ]);
      expect(r, isA<NoDialableNumber>());
      expect((r as NoDialableNumber).problem, NumberProblem.unreadable);
    });

    test('a fax with a code in it is not reported as a code', () {
      final r = pick([phone('*21*0400000401#', 'Fax')]);
      expect((r as NoDialableNumber).problem, NumberProblem.unreadable);
    });

    test('the same number as the fax, saved as a mobile, is still there', () {
      final c = chosen(
        pick([
          phone('0400 000 401', 'Work Fax'),
          phone('0400 000 401', 'Mobile'),
        ], label: NumberLabel.mobile),
      );
      expect(c.phone.label, 'Mobile');
    });
  });

  group('a label whose only number was refused says so (review 6)', () {
    test('a work number with a phone code is reported, not "no work"', () {
      final r = pick([
        phone('*21*0400000401#', 'Work'),
        phone('0400 000 402', 'Mobile'),
      ], label: NumberLabel.work);
      expect(r, isA<NoDialableNumber>());
      expect((r as NoDialableNumber).problem, NumberProblem.codes);
    });

    test('the other labels are not affected', () {
      final c = chosen(
        pick([
          phone('*21*0400000401#', 'Work'),
          phone('0400 000 402', 'Mobile'),
        ], label: NumberLabel.mobile),
      );
      expect(c.phone.label, 'Mobile');
    });

    test('with no label the refused one is simply left out', () {
      final c = chosen(
        pick([
          phone('*21*0400000401#', 'Work'),
          phone('0400 000 402', 'Mobile'),
        ]),
      );
      expect(c.phone.label, 'Mobile');
    });

    test('a good number with that label wins over a refused one', () {
      final c = chosen(
        pick([
          phone('*21*0400000401#', 'Work'),
          phone('02 5550 0403', 'Work'),
        ], label: NumberLabel.work),
      );
      expect(c.phone.number, '02 5550 0403');
    });

    test('a longer label counts: Work Mobile with a code', () {
      final r = pick([
        phone('0400000401,1', 'Work Mobile'),
        phone('02 5550 0402', 'Home'),
      ], label: NumberLabel.work);
      expect((r as NoDialableNumber).problem, NumberProblem.codes);
    });

    test('a number that cannot be read under that label is reported too', () {
      final r = pick([
        phone('12', 'Work'),
        phone('0400 000 402', 'Mobile'),
      ], label: NumberLabel.work);
      expect((r as NoDialableNumber).problem, NumberProblem.unreadable);
    });
  });

  group('numbers that must not be dialled (AC17)', () {
    test('a dangerous number is left out when another is fine', () {
      final c = chosen(
        pick([
          phone('*21*0400000401#', 'Mobile'),
          phone('02 5550 0402', 'Home'),
        ]),
      );
      expect(c.phone.label, 'Home');
    });

    test('a dangerous number is not offered as a choice', () {
      final q = ask(
        pick([
          phone('*21*0400000401#', 'Other'),
          phone('0400 000 402', 'Mobile'),
          phone('02 5550 0403', 'Work'),
        ], label: NumberLabel.home),
      );
      expect(q.options, hasLength(2));
    });

    test('every number dangerous is a refusal that says why', () {
      final r = pick([
        phone('*21*0400000401#', 'Mobile'),
        phone('0400000402,1234', 'Work'),
      ]);
      expect(r, isA<NoDialableNumber>());
      expect((r as NoDialableNumber).problem, NumberProblem.codes);
    });

    test('a number that cannot be read is a refusal', () {
      final r = pick([phone('12', 'Mobile')]);
      expect(r, isA<NoDialableNumber>());
      expect((r as NoDialableNumber).problem, NumberProblem.unreadable);
    });

    test('a contact with no numbers is a refusal', () {
      expect(pick(const []), isA<NoDialableNumber>());
    });

    test('a dangerous number is reported over an unreadable one', () {
      final r = pick([phone('12', 'Mobile'), phone('0400,1', 'Work')]);
      expect((r as NoDialableNumber).problem, NumberProblem.codes);
    });
  });

  group('the number carries what the prompt needs', () {
    test('international is flagged', () {
      final c = chosen(pick([phone('+44 20 7946 0000', 'Mobile')]));
      expect(c.dial.international, isTrue);
      expect(c.dial.dial, '+442079460000');
    });

    test('and is not when it is at home', () {
      expect(
        chosen(pick([phone('+61 400 000 401', 'Mobile')])).dial.international,
        isFalse,
      );
    });

    test('with no home region a country code is flagged', () {
      expect(
        chosen(
          pick([phone('+61 400 000 401', 'Mobile')], home: null),
        ).dial.international,
        isTrue,
      );
    });
  });
}
