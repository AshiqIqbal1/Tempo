import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/call_prompt.dart';
import 'package:tempo/src/calls/call_voice.dart';

// Every name and number here is made up.

const _mum = CallConfirm(
  id: 1,
  messageId: 2,
  line: 'Call Mum, mobile?',
  name: 'Mum',
  label: 'Mobile',
  number: '0400 000 111',
);

const _johns = CallChoose(
  id: 3,
  messageId: 4,
  line: 'Which John do you mean?',
  options: [
    CallOption(index: 0, name: 'John Adams', maskedNumber: '•••• 0131'),
    CallOption(index: 1, name: 'John Baker', maskedNumber: '•••• 0132'),
    CallOption(index: 2, name: 'John Chen', maskedNumber: '•••• 0133'),
  ],
);

const _priya = CallChoose(
  id: 5,
  messageId: 6,
  line: 'Which number for Priya: work or home?',
  forNumbers: true,
  options: [
    CallOption(
      index: 0,
      name: 'Priya',
      label: 'Work',
      maskedNumber: '•••• 0171',
    ),
    CallOption(
      index: 1,
      name: 'Priya',
      label: 'Home',
      maskedNumber: '•••• 0172',
    ),
  ],
);

// Two numbers with the same label: the line tells them apart by their ends.
const _sam = CallChoose(
  id: 7,
  messageId: 8,
  line: 'Which number for Sam Lee: number ending 0161 or number ending 0162?',
  forNumbers: true,
  options: [
    CallOption(
      index: 0,
      name: 'Sam Lee',
      label: 'Mobile',
      maskedNumber: '•••• 0161',
    ),
    CallOption(
      index: 1,
      name: 'Sam Lee',
      label: 'Mobile',
      maskedNumber: '•••• 0162',
    ),
  ],
);

const _explain = CallExplain(id: 9, messageId: 10, line: callExplainLine);

const _phone = CallPhoneExplain(id: 15, messageId: 16, line: phoneExplainLine);

const _off = CallContactsOff(id: 11, messageId: 12, line: contactsOffLine);

const _who = CallWho(id: 13, messageId: 14, line: noNameLine);

CallReplyKind _kind(String said, CallPrompt p) => readCallReply(said, p).kind;

int _index(String said, CallPrompt p) {
  final r = readCallReply(said, p);
  expect(r.kind, CallReplyKind.pick, reason: said);
  return r.index;
}

void main() {
  group('the answer to "Call Mum, mobile?"', () {
    test('only the short list of clear yes phrases confirms', () {
      for (final yes in [
        'yes',
        'Yes.',
        'yeah',
        'yep',
        'go ahead',
        'do it',
        'call',
      ]) {
        expect(_kind(yes, _mum), CallReplyKind.yes, reason: yes);
      }
    });

    test('words that are common in ordinary speech do not', () {
      for (final other in [
        'right',
        'okay',
        'ok',
        'sure',
        'correct',
        'mhm',
        'that is right',
        'yes but',
        'yes call dad',
        'uh yes maybe',
        'stop',
      ]) {
        expect(_kind(other, _mum), CallReplyKind.unclear, reason: other);
      }
    });

    test('a clear no cancels', () {
      for (final no in ['no', 'No!', 'nope', 'cancel', 'never mind']) {
        expect(_kind(no, _mum), CallReplyKind.no, reason: no);
      }
    });

    test('a different sentence is not an answer', () {
      expect(_kind('play some jazz', _mum), CallReplyKind.unclear);
      expect(_kind('', _mum), CallReplyKind.unclear);
    });
  });

  group('the answer to the explanation of the Phone permission', () {
    test('yes goes on, no stops, anything else is unclear', () {
      expect(_kind('yes', _phone), CallReplyKind.yes);
      expect(_kind('go ahead', _phone), CallReplyKind.yes);
      expect(_kind('no', _phone), CallReplyKind.no);
      expect(_kind('okay', _phone), CallReplyKind.unclear);
    });

    test('is said and shown without a digit, and asks for a yes', () {
      final w = callWords(_phone);
      expect(w.say, startsWith(phoneExplainLine));
      expect(w.say, endsWith('Say yes to go on.'));
      expect(w.headline, phoneExplainLine);
      expect(RegExp(r'\d').hasMatch(w.say), isFalse);
      expect(retryLine(_phone), 'Sorry, please say yes or no.');
    });
  });

  group('the answer to the explanation of Contacts', () {
    test('yes goes on, no stops, anything else is unclear', () {
      expect(_kind('yes', _explain), CallReplyKind.yes);
      expect(_kind('go ahead', _explain), CallReplyKind.yes);
      expect(_kind('no', _explain), CallReplyKind.no);
      expect(_kind('okay', _explain), CallReplyKind.unclear);
    });
  });

  group('choosing one of several people by voice', () {
    test('by place in the list', () {
      expect(_index('the first one', _johns), 0);
      expect(_index('first', _johns), 0);
      expect(_index('second', _johns), 1);
      expect(_index('the second one please', _johns), 1);
      expect(_index('third one', _johns), 2);
      expect(_index('number three', _johns), 2);
      expect(_index('one', _johns), 0);
      expect(_index('2', _johns), 1);
      expect(_index('the last one', _johns), 2);
    });

    test('by name, in any case, or by the part that is different', () {
      expect(_index('John Baker', _johns), 1);
      expect(_index('JOHN CHEN', _johns), 2);
      expect(_index('baker', _johns), 1);
      expect(_index('the one called Chen', _johns), 2);
      expect(_index('call Adams', _johns), 0);
    });

    test('a name that fits two of them is not a choice', () {
      expect(_kind('john', _johns), CallReplyKind.unclear);
    });

    test('a place or a name that is not in the list is not a choice', () {
      expect(_kind('the fifth one', _johns), CallReplyKind.unclear);
      expect(_kind('number nine', _johns), CallReplyKind.unclear);
      expect(_kind('Priya', _johns), CallReplyKind.unclear);
      expect(_kind('ending 9999', _johns), CallReplyKind.unclear);
    });

    test('a yes does not pick anyone', () {
      expect(_kind('yes', _johns), CallReplyKind.unclear);
      expect(_kind('yeah go ahead', _johns), CallReplyKind.unclear);
    });

    test('no, neither and cancel end it', () {
      for (final no in ['no', 'neither', 'none of them', 'cancel']) {
        expect(_kind(no, _johns), CallReplyKind.no, reason: no);
      }
    });

    test('something else is not an answer', () {
      expect(_kind('play some jazz', _johns), CallReplyKind.unclear);
    });
  });

  group('choosing one of a person\'s numbers by voice', () {
    test('by label', () {
      expect(_index('work', _priya), 0);
      expect(_index('the home one', _priya), 1);
      expect(_index('on home', _priya), 1);
      expect(_index('her work number', _priya), 0);
      expect(_index('Work.', _priya), 0);
    });

    test('by place', () {
      expect(_index('first', _priya), 0);
      expect(_index('the second one', _priya), 1);
    });

    test('the person\'s name does not tell the numbers apart', () {
      expect(_kind('Priya', _priya), CallReplyKind.unclear);
    });

    test('a label that is not there is not a choice', () {
      expect(_kind('mobile', _priya), CallReplyKind.unclear);
    });

    test('numbers with one label are told apart by place or end', () {
      expect(_kind('mobile', _sam), CallReplyKind.unclear);
      expect(_index('the second one', _sam), 1);
      expect(_index('first', _sam), 0);
    });
  });

  group('the answer to "Who should I call?"', () {
    test('anything but a no is the name', () {
      expect(_kind('Dad', _who), CallReplyKind.name);
      expect(_kind('call Dad', _who), CallReplyKind.name);
      expect(_kind('yes', _who), CallReplyKind.name);
    });

    test('a no ends it, and nothing at all is not an answer', () {
      expect(_kind('no', _who), CallReplyKind.no);
      expect(_kind('never mind', _who), CallReplyKind.no);
      expect(_kind('', _who), CallReplyKind.unclear);
    });
  });

  group('a question about Contacts being off is no question', () {
    test('only no ends it', () {
      expect(_kind('no', _off), CallReplyKind.no);
      expect(_kind('yes', _off), CallReplyKind.unclear);
      expect(_kind('play jazz', _off), CallReplyKind.unclear);
    });
  });

  group('the words of a question', () {
    test('Call Mum, mobile? is said as it is and shows the number', () {
      final w = callWords(_mum);
      expect(w.say, 'Call Mum, mobile?');
      expect(w.headline, 'Call Mum, mobile?');
      expect(w.detail, contains('0400 000 111'));
      expect(w.detail, contains('Say yes'));
    });

    test('an international number says so, and shows it', () {
      const dad = CallConfirm(
        id: 1,
        messageId: 2,
        line: 'Call Dad, mobile, international number?',
        name: 'Dad',
        label: 'Mobile',
        number: '+61 400 000 121',
        international: true,
      );
      final w = callWords(dad);
      expect(w.say, 'Call Dad, mobile, international number?');
      expect(w.detail, contains('International'));
    });

    test('a number is shown and never said', () {
      for (final p in [_mum, _johns, _priya, _sam, _explain, _off, _who]) {
        expect(
          RegExp(r'\d').hasMatch(callWords(p).say),
          isFalse,
          reason: '${p.runtimeType}',
        );
      }
    });

    test('a sentence the recognizer was unsure of says what was heard', () {
      const mun = CallConfirm(
        id: 1,
        messageId: 2,
        line: 'Call Mum, mobile?',
        name: 'Mum',
        label: 'Mobile',
        number: '0400 000 111',
        heard: 'Mun',
      );
      final w = callWords(mun, unsure: true);
      expect(w.say, 'I heard "Mun". Call Mum, mobile?');
      expect(w.headline, w.say);
    });

    test('a guess already says what was heard, and is not said twice', () {
      const guess = CallConfirm(
        id: 1,
        messageId: 2,
        line: 'I heard "Don". I think you mean Dan Smith, mobile. Call them?',
        name: 'Dan Smith',
        label: 'Mobile',
        number: '0400 000 151',
        guess: true,
        heard: 'Don',
      );
      expect(callWords(guess, unsure: true).say, guess.line);
      expect(callWords(guess).say, guess.line);
    });

    test('several people are read out, by name, and the screen has more', () {
      final w = callWords(_johns);
      expect(
        w.say,
        'Which John do you mean? John Adams, John Baker or John Chen.',
      );
      expect(w.headline, 'Which John do you mean?');
      expect(w.detail, contains('John Baker'));
      expect(w.detail, contains('•••• 0132'));
    });

    test('the same name twice is told apart by the label', () {
      const twice = CallChoose(
        id: 1,
        messageId: 2,
        line: 'Which Sam do you mean?',
        options: [
          CallOption(index: 0, name: 'Sam Lee', label: 'Mobile'),
          CallOption(index: 1, name: 'Sam Lee', label: 'Work'),
        ],
      );
      expect(
        callWords(twice).say,
        'Which Sam do you mean? Sam Lee, mobile or Sam Lee, work.',
      );
    });

    test('a person\'s numbers are named by label', () {
      final w = callWords(_priya);
      expect(w.say, 'Which number for Priya: work or home?');
    });

    test('numbers with the same label are said by place, not by digits', () {
      final w = callWords(_sam);
      expect(
        w.say,
        'Which number for Sam Lee: the first number or the second number?',
      );
      // What is shown still tells them apart by their ends.
      expect(w.headline, contains('0161'));
      expect(w.detail, contains('•••• 0162'));
    });

    test('the explanation also says the speech service may be online', () {
      final w = callWords(_explain);
      expect(w.say, startsWith(callExplainLine));
      expect(w.say, contains('online service'));
      expect(w.say, endsWith('Say yes to go on.'));
      expect(w.headline, callExplainLine);
      expect(w.detail, contains('online service'));
    });

    test('who to call is a question with a hint', () {
      final w = callWords(_who);
      expect(w.say, 'Who should I call?');
      expect(w.headline, 'Who should I call?');
      expect(w.detail, 'Say a name from your contacts, or no.');
    });

    test('Contacts off is a statement', () {
      final w = callWords(_off);
      expect(w.say, contactsOffLine);
      expect(w.headline, contactsOffLine);
      expect(w.detail, isNull);
    });
  });

  group('asking again', () {
    test('what is said after an answer that was not clear', () {
      expect(retryLine(_mum), 'Sorry, please say yes or no.');
      expect(retryLine(_explain), 'Sorry, please say yes or no.');
      expect(retryLine(_johns), 'Sorry, which one?');
      expect(retryLine(_priya), 'Sorry, which one?');
    });
  });
}
