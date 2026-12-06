import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/sound.dart';

/// Every word in [group] must have the same [key] as the first one.
void expectSame(String Function(String) key, List<String> group) {
  final first = key(group.first);
  for (final w in group) {
    expect(key(w), first, reason: '$w should sound like ${group.first}');
  }
}

void main() {
  group('soundKey (strict: the same sound spelled differently)', () {
    test('Hindi and Urdu names written in English letters', () {
      expectSame(soundKey, ['rahul', 'rahool', 'rahul']);
      expectSame(soundKey, ['priya', 'pria', 'priyaa']);
      expectSame(soundKey, ['sanjay', 'sanjai']);
      expectSame(soundKey, ['vijay', 'vijai']);
      expectSame(soundKey, ['deepak', 'dipak']);
      expectSame(soundKey, ['amit', 'ameet']);
      expectSame(soundKey, ['sunil', 'suneel']);
      expectSame(soundKey, ['gita', 'geeta']);
      expectSame(soundKey, ['lakshmi', 'laxmi']);
      expectSame(soundKey, ['suresh', 'sures']);
      expectSame(soundKey, ['shreya', 'sreya']);
      expectSame(soundKey, ['vikram', 'wikram']);
      expectSame(soundKey, ['waseem', 'wasim', 'vaseem']);
      expectSame(soundKey, ['qasim', 'kasim']);
      expectSame(soundKey, ['khan', 'kan']);
    });

    test('Tamil names written in English letters', () {
      expectSame(soundKey, ['kavitha', 'kavita']);
      expectSame(soundKey, ['karthik', 'karthick', 'kartik']);
      expectSame(soundKey, ['nithya', 'nitya']);
      expectSame(soundKey, ['pavithra', 'pavitra']);
      expectSame(soundKey, ['dhanush', 'danush']);
      expectSame(soundKey, ['thiru', 'tiru']);
    });

    test('Arabic names written in English letters', () {
      expectSame(soundKey, ['hassan', 'hasan']);
      expectSame(soundKey, ['hussain', 'husain', 'hussein']);
      expectSame(soundKey, ['mohammed', 'mohamed']);
      expectSame(soundKey, ['ghulam', 'gulam']);
      expectSame(soundKey, ['yusuf', 'yousuf']);
    });

    test('English spellings of one sound', () {
      expectSame(soundKey, ['philip', 'filip']);
      expectSame(soundKey, ['catherine', 'katherine']);
      expectSame(soundKey, ['shawn', 'shaun']);
      expectSame(soundKey, ['anna', 'ana']);
      expectSame(soundKey, ['jack', 'jak']);
    });

    test('vowels are kept apart, so different words stay different', () {
      expect(soundKey('bat'), isNot(soundKey('but')));
      expect(soundKey('dan'), isNot(soundKey('don')));
      expect(soundKey('tim'), isNot(soundKey('tom')));
    });

    test('the gh of night is silent and the gh of ghar is a g', () {
      expect(soundKey('night'), soundKey('nit'));
      expect(soundKey('ghar'), soundKey('gar'));
    });

    test('is empty for an empty word', () {
      expect(soundKey(''), '');
    });
  });

  group('looseSoundKey (the vowel is allowed to be misheard)', () {
    test('three letter names that differ in the vowel', () {
      expectSame(looseSoundKey, ['dan', 'don', 'din', 'dun', 'dean']);
      expectSame(looseSoundKey, ['tim', 'tom', 'tam']);
    });

    test('Sean, Shaun and Shawn', () {
      expectSame(looseSoundKey, ['sean', 'shaun', 'shawn', 'shon']);
    });

    test('the many spellings of Muhammad', () {
      expectSame(looseSoundKey, [
        'mohammed',
        'muhammad',
        'mohamed',
        'mohammad',
        'mohamad',
      ]);
    });

    test('Arabic and Hindi names with a different vowel', () {
      expectSame(looseSoundKey, ['khalid', 'khaled']);
      expectSame(looseSoundKey, ['hussein', 'hosein']);
      expectSame(looseSoundKey, ['shreya', 'shriya']);
      expectSame(looseSoundKey, ['murugan', 'murugun']);
    });

    test('different consonants stay different', () {
      expect(looseSoundKey('dan'), isNot(looseSoundKey('dam')));
      expect(looseSoundKey('rahul'), isNot(looseSoundKey('raman')));
    });
  });

  group('voicedSoundKey (Tamil t and d, k and g, p and b are one letter)', () {
    test('Tamil names where the script has one letter for both', () {
      expectSame(voicedSoundKey, ['senthil', 'sendhil', 'chenthil']);
      expectSame(voicedSoundKey, ['sathya', 'sadhya', 'satya']);
      expectSame(voicedSoundKey, ['kumar', 'gumar']);
    });

    test('plainly different names stay different', () {
      expect(voicedSoundKey('senthil'), isNot(voicedSoundKey('selvam')));
    });
  });

  group('canonicalWord (family words and spellings of one name)', () {
    test('mum, mom and the rest are one word', () {
      expectSame(canonicalWord, [
        'mum',
        'mom',
        'mother',
        'mummy',
        'mommy',
        'mama',
        'mamma',
        'ma',
        'ibu',
      ]);
    });

    test('dad, papa and the rest are one word', () {
      expectSame(canonicalWord, [
        'dad',
        'daddy',
        'papa',
        'father',
        'pa',
        'ayah',
        'bapak',
      ]);
    });

    test('the two families are not each other', () {
      expect(canonicalWord('mum'), isNot(canonicalWord('dad')));
    });

    test('grandparents are their own words', () {
      expectSame(canonicalWord, ['grandma', 'granny', 'grandmother', 'nana']);
      expectSame(canonicalWord, ['grandpa', 'grandad', 'granddad']);
      expect(canonicalWord('grandma'), isNot(canonicalWord('mum')));
    });

    test('common names with many spellings', () {
      expectSame(canonicalWord, ['sean', 'shaun', 'shawn', 'shon']);
      expectSame(canonicalWord, [
        'mohammed',
        'muhammad',
        'mohamed',
        'mohammad',
        'mohamad',
      ]);
      expectSame(canonicalWord, ['ahmed', 'ahmad']);
      expectSame(canonicalWord, ['aisha', 'ayesha', 'aysha']);
      expectSame(canonicalWord, ['yusuf', 'yousef', 'youssef', 'yusef']);
    });

    test('titles and their short forms', () {
      expectSame(canonicalWord, ['doctor', 'dr']);
      expectSame(canonicalWord, ['aunt', 'aunty', 'auntie']);
      expectSame(canonicalWord, ['mister', 'mr']);
      expectSame(canonicalWord, ['professor', 'prof']);
    });

    test('a word that is in no group is itself', () {
      expect(canonicalWord('zorblax'), 'zorblax');
      expect(canonicalWord('dan'), 'dan');
    });

    test('names in other languages for mum are not guessed (v1)', () {
      expect(canonicalWord('amma'), 'amma');
      expect(canonicalWord('amma'), isNot(canonicalWord('mum')));
      expect(canonicalWord('appa'), isNot(canonicalWord('dad')));
    });
  });
}
