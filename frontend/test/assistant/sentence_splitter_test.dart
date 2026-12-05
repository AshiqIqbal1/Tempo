import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/sentence_splitter.dart';

/// Everything the splitter says for [deltas] fed one after another, then
/// flushed.
List<String> _speak(Iterable<String> deltas, {SentenceSplitter? splitter}) {
  final s = splitter ?? SentenceSplitter();
  return [for (final d in deltas) ...s.add(d), ...s.flush()];
}

void main() {
  group('SentenceSplitter', () {
    test('says nothing until a sentence is finished', () {
      final s = SentenceSplitter();
      expect(s.add('Sure, I can'), isEmpty);
      expect(s.add(' do that'), isEmpty);
    });

    test('a sentence is finished when the next word starts', () {
      final s = SentenceSplitter();
      expect(s.add('Playing it now.'), isEmpty, reason: 'the end is not known');
      expect(s.add(' Enjoy'), ['Playing it now.']);
    });

    test('the first finished sentence comes out before the reply is over', () {
      final s = SentenceSplitter();
      final spoken = <String>[];
      for (final piece in [
        'Sure',
        '. ',
        'Here',
        ' is ',
        'some',
        ' rock',
        '.',
      ]) {
        spoken.addAll(s.add(piece));
        if (piece == 'Here') {
          expect(spoken, ['Sure.'], reason: 'spoken at the first sentence end');
        }
      }
      expect(spoken, ['Sure.']);
      expect(s.flush(), ['Here is some rock.']);
    });

    test('takes several sentences out of one piece', () {
      final s = SentenceSplitter();
      expect(s.add('Hi there. How are you? Fine! '), [
        'Hi there.',
        'How are you?',
        'Fine!',
      ]);
      expect(s.flush(), isEmpty);
    });

    test('flush says the sentence that was waiting for its end', () {
      final s = SentenceSplitter();
      expect(s.add('All done.'), isEmpty);
      expect(s.flush(), ['All done.']);
      expect(s.flush(), isEmpty, reason: 'only once');
    });

    test('flush says a last sentence that has no full stop', () {
      expect(_speak(['Playing your music']), ['Playing your music']);
    });

    test('gives the same sentences however the text is cut', () {
      const text = 'Playing Song One by Artist. Want another? Say so! Done.';
      final whole = _speak([text]);
      expect(whole, [
        'Playing Song One by Artist.',
        'Want another?',
        'Say so!',
        'Done.',
      ]);
      for (var size = 1; size <= text.length; size++) {
        final pieces = [
          for (var i = 0; i < text.length; i += size)
            text.substring(i, (i + size).clamp(0, text.length)),
        ];
        expect(_speak(pieces), whole, reason: 'pieces of $size');
      }
    });

    test('a decimal point does not end a sentence', () {
      expect(_speak(['It runs 3.5 minutes. Next up is rock.']), [
        'It runs 3.5 minutes.',
        'Next up is rock.',
      ]);
      expect(_speak(['It runs 3', '.', '5 minutes.']), [
        'It runs 3.5 minutes.',
      ]);
    });

    test('abbreviations and initials do not end a sentence', () {
      expect(_speak(['Dr. Dre is next. Then J. Cole.']), [
        'Dr. Dre is next.',
        'Then J. Cole.',
      ]);
      expect(_speak(['Try rock, e.g. Queen. Okay.']), [
        'Try rock, e.g. Queen.',
        'Okay.',
      ]);
    });

    test('an ellipsis ends a sentence', () {
      expect(_speak(['Hmm... okay.']), ['Hmm...', 'okay.']);
    });

    test('a quote or bracket after the full stop stays with its sentence', () {
      expect(_speak(['He said "go." Then left. (Really.) Yes.']), [
        'He said "go."',
        'Then left.',
        '(Really.)',
        'Yes.',
      ]);
    });

    test('a line break ends a sentence', () {
      expect(_speak(['First line\nSecond line']), [
        'First line',
        'Second line',
      ]);
    });

    test('a very long run without an end is cut at a space', () {
      final words = List.filled(60, 'word').join(' ');
      final out = _speak([words], splitter: SentenceSplitter(maxChars: 80));
      expect(out.length, greaterThan(1));
      for (final part in out) {
        expect(part.length, lessThanOrEqualTo(80));
        expect(part, isNot(startsWith(' ')));
        expect(part, isNot(endsWith(' ')));
      }
      expect(out.join(' '), words);
    });

    test('empty pieces and blank sentences say nothing', () {
      expect(_speak(['', '   ', '\n\n']), isEmpty);
      expect(
        _speak(['. . .']).where((p) => speakableText(p).isNotEmpty),
        isEmpty,
      );
    });

    test('reset forgets what was waiting', () {
      final s = SentenceSplitter()..add('Never said');
      s.reset();
      expect(s.flush(), isEmpty);
    });
  });

  group('speakableText', () {
    test('drops markdown marks', () {
      expect(
        speakableText('**Playing** _Song_ by `Artist`'),
        'Playing Song by Artist',
      );
      expect(speakableText('# Heading'), 'Heading');
      expect(speakableText('- one'), 'one');
    });

    test('keeps the words of a link, not its address', () {
      expect(speakableText('See [this](http://x.test/a) now'), 'See this now');
    });

    test('drops emoji', () {
      expect(
        speakableText('Playing it \u{1F3B5} now \u{1F3B8}'),
        'Playing it now',
      );
    });

    test('collapses spacing', () {
      expect(speakableText('  too   many\n spaces  '), 'too many spaces');
    });

    test('leaves nothing for a sentence that was only marks', () {
      expect(speakableText('***'), isEmpty);
      expect(speakableText('\u{1F3B5}'), isEmpty);
    });
  });
}
