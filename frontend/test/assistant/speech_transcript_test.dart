import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/speech_transcript.dart';

SpeechTranscript _said(List<String> results) {
  final t = SpeechTranscript();
  for (final r in results) {
    t.add(r);
  }
  return t;
}

void main() {
  group('one stretch of speech', () {
    test('nothing said yet is empty', () {
      final t = SpeechTranscript();
      expect(t.isEmpty, isTrue);
      expect(t.text, '');
      expect(t.confidence, 0);
    });

    test('growing results are the latest one', () {
      final t = SpeechTranscript();
      for (final r in ['play', 'play moon', 'play moon river']) {
        t.add(r);
        expect(t.text, r);
      }
      expect(t.isEmpty, isFalse);
    });

    test('the same result again changes nothing', () {
      expect(_said(['play moon', 'play moon', 'play moon']).text, 'play moon');
    });

    test('a revision of the words after the first is not doubled', () {
      final t = SpeechTranscript();
      t.add('play moon bay');
      t.add('play munbe vaa');
      expect(t.text, 'play munbe vaa');
      t.add('play moon river');
      expect(t.text, 'play moon river');
    });

    test('case and punctuation do not make it a new segment', () {
      final t = _said(['Play moon river.', 'play moon river please']);
      expect(t.text, 'play moon river please');
    });

    test('letters beyond ASCII count as letters', () {
      final t = _said(['Café au lait!', 'café au lait please']);
      expect(t.text, 'café au lait please');
    });

    test('extra spaces are squeezed', () {
      expect(_said(['  play   moon ']).text, 'play moon');
    });
  });

  group('a new segment after a pause', () {
    test('words that do not start like the last ones are added after them', () {
      final t = SpeechTranscript();
      t.add('play moon river');
      t.add('and');
      expect(t.text, 'play moon river and');
      t.add('and then');
      t.add('and then skip');
      expect(t.text, 'play moon river and then skip');
    });

    test('three segments', () {
      final t = _said([
        'play moon river',
        'and then',
        'and then skip',
        'thanks',
        'thanks a lot',
      ]);
      expect(t.text, 'play moon river and then skip thanks a lot');
    });

    test('the caption never loses the earlier segments as it grows', () {
      final t = SpeechTranscript();
      t.add('play moon river');
      for (final r in ['and', 'and then', 'and then skip']) {
        t.add(r);
        expect(t.text, startsWith('play moon river'));
      }
    });

    test('a result that holds the last segment and more is the same one', () {
      final t = _said(['play moon river', 'and', 'now and then']);
      expect(t.text, 'play moon river now and then');
    });

    test('a final that says the whole sentence again is not doubled', () {
      final t = _said(['play moon river', 'and then skip']);
      t.add('Play moon river and then skip.');
      expect(t.text, 'Play moon river and then skip.');
    });

    test('a blank in between changes nothing', () {
      final t = _said([
        'play moon river',
        '',
        'and then',
        '   ',
        'and then skip',
      ]);
      expect(t.text, 'play moon river and then skip');
    });
  });

  group('the recognizer says a segment is finished', () {
    test('a result with the same first word is then a new segment', () {
      final t = SpeechTranscript();
      t.add('play moon river', segmentDone: true);
      t.add('play something else');
      expect(t.text, 'play moon river play something else');
    });

    test('a result that holds the finished segment is still the same one', () {
      final t = SpeechTranscript();
      t.add('play moon river', segmentDone: true);
      t.add('play moon river please');
      expect(t.text, 'play moon river please');
    });

    test('a segment is finished only until the next result', () {
      final t = SpeechTranscript();
      t.add('play moon river', segmentDone: true);
      t.add('and then');
      t.add('and then skip');
      expect(t.text, 'play moon river and then skip');
    });

    test('a finished segment repeated as finished is not doubled', () {
      final t = SpeechTranscript();
      t.add('play moon river');
      t.add('play moon river', segmentDone: true);
      t.add('play moon river', segmentDone: true);
      expect(t.text, 'play moon river');
    });
  });

  group('segments', () {
    test('nothing said yet has none', () {
      expect(SpeechTranscript().segments, isEmpty);
    });

    test('a growing result is one', () {
      expect(_said(['call', 'call mum']).segments, ['call mum']);
    });

    test('a revised first word is two, and text is them joined', () {
      final t = _said(['cool', 'call mum']);
      expect(t.segments, ['cool', 'call mum']);
      expect(t.text, 'cool call mum');
    });

    test('a pause and new words are two', () {
      expect(_said(['play moon river', 'and more']).segments, [
        'play moon river',
        'and more',
      ]);
    });

    test('clear forgets them', () {
      final t = _said(['cool', 'call mum'])..clear();
      expect(t.segments, isEmpty);
    });
  });

  group('blank results', () {
    test('add nothing and say so', () {
      final t = SpeechTranscript();
      expect(t.add(''), isFalse);
      expect(t.add('   '), isFalse);
      expect(t.add('...'), isFalse);
      expect(t.isEmpty, isTrue);
      expect(t.text, '');
    });

    test('take nothing away', () {
      final t = _said(['play moon']);
      expect(t.add(' '), isFalse);
      expect(t.text, 'play moon');
    });

    test('words say so', () {
      expect(SpeechTranscript().add('play'), isTrue);
    });
  });

  group('confidence', () {
    test('is zero when the recognizer gave none', () {
      expect(_said(['play moon']).confidence, 0);
    });

    test('is the latest one for one segment', () {
      final t = SpeechTranscript();
      t.add('play', confidence: 0.4);
      t.add('play moon', confidence: 0.9);
      expect(t.confidence, 0.9);
    });

    test('is the lowest of the segments, so a doubtful one is confirmed', () {
      final t = SpeechTranscript();
      t.add('play moon river', confidence: 0.5);
      t.add('and then skip', confidence: 0.9);
      expect(t.confidence, 0.5);
    });

    test('ignores the segments it gave none for', () {
      final t = SpeechTranscript();
      t.add('play moon river');
      t.add('and then skip', confidence: 0.8);
      expect(t.confidence, 0.8);
    });
  });

  group('clear', () {
    test('forgets everything, finished segments and the open one', () {
      final t = _said(['play moon river', 'and then skip']);
      t.add('thanks', confidence: 0.7, segmentDone: true);
      t.clear();
      expect(t.isEmpty, isTrue);
      expect(t.text, '');
      expect(t.confidence, 0);
      t.add('play something');
      expect(t.text, 'play something');
    });
  });

  // What words alone cannot tell. These pin the rule so a change to it is a
  // decision, not an accident.
  group('known limits', () {
    test('a new segment with the first word of the last one replaces it', () {
      // Nothing says "play moon river" was finished, and a revision looks the
      // same: "play moon bay" then "play munbe vaa".
      expect(
        _said(['play moon river', 'play something else']).text,
        'play something else',
      );
    });

    test('a revision of the first word is kept as a new segment', () {
      expect(
        _said(['plea moon', 'play moon bay']).text,
        'plea moon play moon bay',
      );
    });

    test('a new segment that starts with all the finished words and goes on '
        'is taken as the whole sentence said again', () {
      expect(_said(['yes', 'no', 'yes please']).text, 'yes please');
    });

    test('a new segment that only repeats the finished words is added', () {
      expect(_said(['yes', 'no', 'yes']).text, 'yes no yes');
    });
  });
}
