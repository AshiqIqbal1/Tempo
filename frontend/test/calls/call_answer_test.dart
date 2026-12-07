import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/call_answer.dart';
import 'package:tempo/src/calls/call_prompt.dart';

void main() {
  group('a clear yes', () {
    for (final said in [
      'yes',
      'Yes',
      'YES!',
      'yeah',
      'yep',
      'yup',
      'yes please',
      'go ahead',
      'Go ahead.',
      'do it',
      'call',
      '  yes  ',
      'yes,  please',
    ]) {
      test('"$said" confirms', () {
        expect(readCallAnswer(said), CallAnswer.yes);
      });
    }
  });

  group('everyday words are not a yes', () {
    // These are common in ordinary speech and in the middle of other
    // sentences, so they do not confirm a call (spec AC19).
    for (final said in [
      'right',
      'okay',
      'ok',
      'sure',
      'correct',
      'fine',
      'mhm',
      'uh huh',
      'i guess',
      'maybe',
      'yes but',
      'yes no',
      'yes call dad',
      'call mum',
      'call him',
      'yesterday',
      'yesss',
      'say yes',
    ]) {
      test('"$said" does not confirm', () {
        expect(readCallAnswer(said), isNot(CallAnswer.yes));
      });
    }
  });

  group('a clear no', () {
    for (final said in [
      'no',
      'No.',
      'nope',
      'nah',
      'cancel',
      'never mind',
      'nevermind',
      'no thanks',
      "don't",
      'do not',
      "don't call",
      'no please',
    ]) {
      test('"$said" cancels', () {
        expect(readCallAnswer(said), CallAnswer.no);
      });
    }
  });

  group('anything else', () {
    for (final said in [
      '',
      '   ',
      'play something',
      'pause',
      'stop',
      'no yes',
      'not now maybe',
      'nobody',
      'normal',
    ]) {
      test('"$said" is neither', () {
        expect(readCallAnswer(said), CallAnswer.other);
      });
    }
  });

  group('a choice said in words', () {
    const people = [
      CallOption(index: 0, name: 'John Adams', maskedNumber: '•••• 0131'),
      CallOption(index: 1, name: 'John Baker', maskedNumber: '•••• 0132'),
      CallOption(index: 2, name: 'John Chen', maskedNumber: '•••• 0133'),
    ];
    const numbers = [
      CallOption(index: 0, name: 'Priya', label: 'Work'),
      CallOption(index: 1, name: 'Priya', label: 'Home'),
    ];

    test('by place', () {
      expect(readCallChoice('first', people), 0);
      expect(readCallChoice('the second one', people), 1);
      expect(readCallChoice('Third.', people), 2);
      expect(readCallChoice('2', people), 1);
      expect(readCallChoice('number one', people), 0);
      expect(readCallChoice('the last one', people), 2);
      expect(readCallChoice('the first one please', numbers), 0);
    });

    test('a place that is not there is nothing', () {
      expect(readCallChoice('fourth', people), isNull);
      expect(readCallChoice('3', numbers), isNull);
    });

    test('by name', () {
      expect(readCallChoice('John Baker', people), 1);
      expect(readCallChoice('baker', people), 1);
      expect(readCallChoice('the Chen one', people), 2);
    });

    test('by label', () {
      expect(readCallChoice('work', numbers), 0);
      expect(readCallChoice('on home', numbers), 1);
      expect(readCallChoice('Priya home', numbers), 1);
    });

    test('a word that fits several is nothing', () {
      expect(readCallChoice('John', people), isNull);
      expect(readCallChoice('Priya', numbers), isNull);
    });

    test('a word that fits none is nothing', () {
      expect(readCallChoice('Zorblax', people), isNull);
      expect(readCallChoice('banana split', people), isNull);
      expect(readCallChoice('', people), isNull);
      expect(readCallChoice('yes', people), isNull);
      expect(readCallChoice('no', people), isNull);
    });
  });

  group('a message that is clearly a new request', () {
    for (final said in [
      'play something',
      'Play Munbe Vaa',
      'add this to gym',
      'what is playing',
      'turn it up',
      'volume down',
      'skip this',
      'shuffle my library',
      'hey tempo play rock',
    ]) {
      test('"$said"', () => expect(looksLikeNewRequest(said), isTrue));
    }
    for (final said in [
      'John Smith',
      'the second one',
      'Priya work',
      'no, Dad',
      'yes call Mum',
      'banana split',
      'Mum',
      'okay',
      '',
    ]) {
      test('"$said" is not', () => expect(looksLikeNewRequest(said), isFalse));
    }
  });
}
