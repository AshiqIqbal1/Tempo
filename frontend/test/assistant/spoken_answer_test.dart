import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/spoken_answer.dart';

void main() {
  group('a yes', () {
    for (final said in [
      'yes',
      'Yes.',
      'yeah',
      'yep',
      "That's right",
      'that is right',
      'go ahead',
      'send it',
      'OK',
    ]) {
      test('"$said"', () => expect(readAnswer(said), SpokenAnswer.yes));
    }
  });

  group('a no', () {
    for (final said in [
      'no',
      'No!',
      'nope',
      'wrong',
      'never mind',
      'try again',
      "that's wrong",
    ]) {
      test('"$said"', () => expect(readAnswer(said), SpokenAnswer.no));
    }
  });

  group('neither', () {
    test('a sentence that only starts with a no is a sentence', () {
      expect(readAnswer('no more rain'), SpokenAnswer.other);
      expect(readAnswer('yes sir i can boogie'), SpokenAnswer.other);
    });

    test('the sentence said again', () {
      expect(readAnswer('play moongil thottam'), SpokenAnswer.other);
    });

    test('nothing at all', () => expect(readAnswer('  '), SpokenAnswer.other));
  });
}
