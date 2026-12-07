import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/speech.dart';
import 'package:tempo/src/assistant/voice_labels.dart';

SpeechVoice _v(
  String name,
  String locale, {
  String? quality,
  bool? networkRequired,
}) => SpeechVoice(
  name: name,
  locale: locale,
  quality: quality,
  networkRequired: networkRequired,
);

List<String> _titles(List<SpeechVoice> voices) => [
  for (final l in voiceLabels(voices)) l.title,
];

void main() {
  group('titles', () {
    test('are the language, the region in brackets and a voice number', () {
      expect(_titles([_v('a', 'en-US')]), ['English (US), voice 1']);
    });

    test('count the voices of each locale in list order from 1', () {
      final titles = _titles([
        _v('a', 'en-US'),
        _v('b', 'en-GB'),
        _v('c', 'en-US'),
        _v('d', 'fr-FR'),
        _v('e', 'en-US'),
      ]);
      expect(titles, [
        'English (US), voice 1',
        'English (UK), voice 1',
        'English (US), voice 2',
        'French (FR), voice 1',
        'English (US), voice 3',
      ]);
    });

    test('show GB as UK and every other region as its code', () {
      expect(_titles([_v('a', 'en-GB'), _v('b', 'de-AT'), _v('c', 'es-419')]), [
        'English (UK), voice 1',
        'German (AT), voice 1',
        'Spanish (419), voice 1',
      ]);
    });

    test('accept en-US, en_US and an engine locale like en-us alike', () {
      expect(_titles([_v('a', 'en_US'), _v('b', 'en-us'), _v('c', 'EN-us')]), [
        'English (US), voice 1',
        'English (US), voice 2',
        'English (US), voice 3',
      ]);
    });

    test('leave out the brackets when the locale has no region', () {
      expect(_titles([_v('a', 'hi'), _v('b', 'hi')]), [
        'Hindi, voice 1',
        'Hindi, voice 2',
      ]);
    });

    test('name the common languages', () {
      const names = {
        'en': 'English',
        'es': 'Spanish',
        'fr': 'French',
        'de': 'German',
        'it': 'Italian',
        'pt': 'Portuguese',
        'nl': 'Dutch',
        'ja': 'Japanese',
        'ko': 'Korean',
        'zh': 'Chinese',
        'hi': 'Hindi',
        'ar': 'Arabic',
        'ru': 'Russian',
        'tr': 'Turkish',
        'pl': 'Polish',
        'sv': 'Swedish',
        'da': 'Danish',
        'nb': 'Norwegian',
        'no': 'Norwegian',
        'fi': 'Finnish',
        'id': 'Indonesian',
        'th': 'Thai',
        'vi': 'Vietnamese',
        'uk': 'Ukrainian',
        'cs': 'Czech',
        'el': 'Greek',
        'he': 'Hebrew',
        'hu': 'Hungarian',
        'ro': 'Romanian',
      };
      for (final e in names.entries) {
        expect(_titles([_v('a', e.key)]), [
          '${e.value}, voice 1',
        ], reason: e.key);
      }
    });

    test('fall back to the locale code for a language it does not know', () {
      expect(_titles([_v('a', 'xx-YY'), _v('b', 'xx-YY')]), [
        'xx-YY, voice 1',
        'xx-YY, voice 2',
      ]);
    });

    test('ignore a script between the language and the region', () {
      expect(_titles([_v('a', 'zh-Hans-CN')]), ['Chinese (CN), voice 1']);
    });

    test('number a voice with no locale at all', () {
      expect(_titles([_v('a', ''), _v('b', '')]), ['Voice 1', 'Voice 2']);
    });

    test('keep the voice each label is for', () {
      final voices = [_v('a', 'en-US'), _v('b', 'fr-FR')];
      expect([for (final l in voiceLabels(voices)) l.voice], voices);
    });
  });

  group('descriptions', () {
    test('say higher quality for high and very high', () {
      final labels = voiceLabels([
        _v('a', 'en-US', quality: 'high'),
        _v('b', 'en-US', quality: 'very high'),
      ]);
      expect(
        [for (final l in labels) l.description],
        ['higher quality', 'higher quality'],
      );
    });

    test('say standard for anything else', () {
      final labels = voiceLabels([
        _v('a', 'en-US', quality: 'normal'),
        _v('b', 'en-US', quality: 'low'),
        _v('c', 'en-US', quality: 'very low'),
        _v('d', 'en-US', quality: 'unknown'),
        _v('e', 'en-US'),
      ]);
      expect([for (final l in labels) l.description], everyElement('standard'));
    });
  });

  group('network need', () {
    bool? need(SpeechVoice v) => voiceLabels([v]).single.needsNetwork;

    test('is what the engine says when it says', () {
      expect(need(_v('a-local', 'en-US', networkRequired: true)), isTrue);
      expect(need(_v('a-network', 'en-US', networkRequired: false)), isFalse);
    });

    test('is read from the end of the name when the engine does not say', () {
      expect(need(_v('en-us-x-iob-network', 'en-US')), isTrue);
      expect(need(_v('en-us-x-iob-local', 'en-US')), isFalse);
    });

    test('is unknown when neither says', () {
      expect(need(_v('Samantha', 'en-US')), isNull);
    });
  });

  group('SpeechVoice', () {
    test('is the same voice by name and locale, whatever else is known', () {
      final plain = _v('a', 'en-US');
      final rich = _v('a', 'en-US', quality: 'high', networkRequired: false);
      expect(plain, rich);
      expect(plain.hashCode, rich.hashCode);
      expect(plain, isNot(_v('a', 'en-GB')));
    });
  });
}
