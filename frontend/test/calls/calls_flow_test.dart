import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/calls.dart';

// A sentence in, a number to dial out, the way the chat controller will
// chain these. Every name and number here is made up.

CallContact c(
  String id,
  String name,
  List<ContactPhone> numbers, {
  String? nickname,
}) => CallContact(
  id: id,
  displayName: name,
  nickname: nickname,
  numbers: numbers,
);

/// [ascii] with every printable ASCII character written full width (U+FF01
/// to U+FF5E). The space stays a plain space. Built from numbers, not typed.
String wide(String ascii) => String.fromCharCodes(
  ascii.runes.map((r) => r > 0x20 && r < 0x7F ? r + 0xFEE0 : r),
);

final book = [
  c('1', 'Mum', [
    const ContactPhone(number: '0400 000 111', label: 'Mobile'),
    const ContactPhone(number: '02 5550 0112', label: 'Home'),
    const ContactPhone(number: '02 5550 0113', label: 'Work'),
  ]),
  c('2', 'Dad', [
    const ContactPhone(number: '+61 400 000 121', label: 'Mobile'),
  ]),
  c('3', 'John Adams', [const ContactPhone(number: '0400 000 131')]),
  c('4', 'John Baker', [const ContactPhone(number: '0400 000 132')]),
  c('5', 'John Chen', [const ContactPhone(number: '0400 000 133')]),
  c('6', 'Aunt Beatrix', [
    const ContactPhone(number: '+44 20 7946 0001', label: 'Mobile'),
  ]),
  c('7', 'Dr Okafor', [
    const ContactPhone(number: '*21*0400000141#', label: 'Mobile'),
  ]),
  c('8', 'Cousin Wen', [
    const ContactPhone(number: '0011 44 20 7946 0958', label: 'Mobile'),
  ]),
];

/// The full chain for one sentence, or a note of where it stopped.
String run(String said) {
  final request = readCallPhrase(said);
  if (request == null) return 'not a call';
  if (request.dialsDigits) return 'digits';
  if (!request.hasName) return 'who';
  final match = matchCall(request, book, homeCountryCode: '61');
  CallContact? who;
  switch (match) {
    case NoContact():
      return 'no contact';
    case SeveralContacts(:final candidates):
      return 'several ${candidates.length}';
    case SureContact(:final candidate):
      who = candidate.contact;
    case GuessContact(:final candidate):
      who = candidate.contact;
  }
  final choice = chooseNumber(who, label: request.label, homeCountryCode: '61');
  return switch (choice) {
    ChosenNumber(:final dial) =>
      'dial ${dial.dial}${dial.international ? ' international' : ''}',
    AskWhichNumber(:final options, :final labelMissing) =>
      'ask ${options.length}${labelMissing ? ' label missing' : ''}',
    NoDialableNumber(:final problem) => 'refused ${problem.name}',
  };
}

void main() {
  group('a sentence all the way to a number', () {
    test('call Dad: one number, national form kept as saved with a plus', () {
      expect(run('call Dad'), 'dial +61400000121');
    });

    test('Mum has three numbers: the only mobile is used (AC8)', () {
      expect(run('call mum'), 'dial 0400000111');
    });

    test('Mum on her work phone (AC8, I7)', () {
      expect(
        run('hey tempo can you please call my mum on her work phone'),
        'dial 0255500113',
      );
      expect(run('give mum a ring at home'), 'dial 0255500112');
    });

    test('a label she has no number for asks, and says so', () {
      expect(run('call dad on work'), 'ask 1 label missing');
    });

    test('International is flagged (AC18)', () {
      expect(run('call auntie beatrix'), 'dial +442079460001 international');
    });

    test('a 00 number is dialled as saved and flagged international', () {
      expect(run('call cousin wen'), 'dial 0011442079460958 international');
    });

    test('a number with a phone code is refused (AC17)', () {
      expect(run('call dr okafor'), 'refused codes');
    });

    test('three Johns are three choices (AC7)', () {
      expect(run('call john'), 'several 3');
      expect(run('call john baker'), 'dial 0400000132');
    });

    test('nobody by that name (AC6, Q4)', () {
      expect(run('call Zorblax'), 'no contact');
      expect(run('call me maybe'), 'no contact');
    });

    test('call it a night is deliberately not a call', () {
      // One of the two deliberate exceptions to Q4: "call it ..." names a
      // thing, so it goes on to the assistant. It used to stop at "no contact".
      expect(run('call it a night'), 'not a call');
      expect(run('call the playlist Road Trip'), 'not a call');
      expect(run('dial it down'), 'not a call');
      expect(run('dial down the volume'), 'not a call');
    });

    test('a sentence typed in full width letters finds Mum', () {
      expect(run('${wide('CALL')} ${wide('MUM')}'), 'dial 0400000111');
      expect(run(wide('pls call mum')), 'dial 0400000111');
    });

    test('more ways to say it all the way to a number', () {
      expect(run("i'll call mum on speaker"), 'dial 0400000111');
      expect(run('would you mind calling mum'), 'dial 0400000111');
      expect(run('do you mind giving mum a call'), 'dial 0400000111');
      expect(run('get hold of dad'), 'dial +61400000121');
      expect(run('give mum a missed call at home'), 'dial 0255500112');
      expect(run('contact dad right away'), 'dial +61400000121');
    });

    test('no name, and digits', () {
      expect(run('call'), 'who');
      expect(run('hey tempo, make a call'), 'who');
      expect(run('call 0412 345 678'), 'digits');
      expect(run('call nine one one'), 'digits');
    });

    test('a sentence that is not a call is left alone (AC21 starts here)', () {
      expect(run('play call me maybe'), 'not a call');
      expect(run('pause'), 'not a call');
      expect(run('what is playing'), 'not a call');
    });
  });

  group('nothing prints a name or a number (P2)', () {
    test('toString holds neither', () {
      const secretName = 'Zelda Quill';
      const secretNumber = '0499 888 777';
      final contact = c('9', secretName, [
        const ContactPhone(number: secretNumber, label: 'Mobile'),
      ], nickname: 'Zed');
      final request = readCallPhrase('call Zelda Quill on mobile')!;
      final match = matchCall(request, [contact]);
      final choice = chooseNumber(contact);
      final check = checkNumber(secretNumber);
      final shown = [
        contact,
        contact.numbers.first,
        request,
        request.alternative,
        match,
        choice,
        check,
        if (match is SureContact) match.candidate,
        if (choice is ChosenNumber) ...[choice.dial, choice.phone],
      ].map((o) => '$o').join(' ');
      for (final secret in ['Zelda', 'Quill', 'Zed', '0499', '888', '777']) {
        expect(shown.contains(secret), isFalse, reason: secret);
      }
      expect(match, isA<SureContact>());
    });
  });
}
