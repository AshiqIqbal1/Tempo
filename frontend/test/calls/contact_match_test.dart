import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/call_phrase.dart';
import 'package:tempo/src/calls/contact.dart';
import 'package:tempo/src/calls/contact_match.dart';
import 'package:tempo/src/calls/fold.dart';

// Every name and number here is made up.

var _next = 0;

CallContact person(
  String name, {
  String? number,
  List<ContactPhone>? numbers,
  String? nickname,
}) {
  final id = 'c${_next++}';
  // Each made-up person gets a number of their own unless one is given.
  final own =
      '+61 400 ${(100000 + _next).toString().substring(0, 3)} '
      '${(100000 + _next).toString().substring(3)}';
  return CallContact(
    id: id,
    displayName: name,
    nickname: nickname,
    numbers: numbers ?? [ContactPhone(number: number ?? own)],
  );
}

ContactMatch match(
  String name,
  List<CallContact> book, {
  String? home = '61',
  NumberLabel? label,
}) => matchContacts(
  CallRequest(name: name, label: label),
  book,
  homeCountryCode: home,
);

CallCandidate sure(ContactMatch m) {
  expect(m, isA<SureContact>(), reason: 'expected a sure match, got $m');
  return (m as SureContact).candidate;
}

CallCandidate guess(ContactMatch m) {
  expect(m, isA<GuessContact>(), reason: 'expected a guess, got $m');
  return (m as GuessContact).candidate;
}

List<CallCandidate> several(ContactMatch m) {
  expect(m, isA<SeveralContacts>(), reason: 'expected several, got $m');
  return (m as SeveralContacts).candidates;
}

/// The name of the best candidate of any answer, or null for no match.
String? best(ContactMatch m) => switch (m) {
  NoContact() => null,
  SureContact(:final candidate) => candidate.contact.displayName,
  GuessContact(:final candidate) => candidate.contact.displayName,
  SeveralContacts(:final candidates) => candidates.first.contact.displayName,
};

/// The best candidate of any answer that has one.
CallCandidate top(ContactMatch m) => switch (m) {
  NoContact() => throw StateError('no match'),
  SureContact(:final candidate) => candidate,
  GuessContact(:final candidate) => candidate,
  SeveralContacts(:final candidates) => candidates.first,
};

CallCandidate cand(int score, MatchKind kind, [String name = 'x']) =>
    CallCandidate(person(name), score, kind);

void main() {
  late List<CallContact> book;

  setUp(() {
    book = [
      person('Mum'),
      person('Dad'),
      person('Dan Smith'),
      person('Sean Mallory'),
      person('Rahul Verma'),
      person('Priya Nair'),
      person('José Alvarez'),
      person('Margaret Hale', nickname: 'Maggie'),
      person('Aunt Beatrix'),
      person('Dr. Okafor'),
    ];
  });

  group('the bar', () {
    test('is the same as the song matcher\'s', () {
      expect(confidentScore, 85);
      expect(confidentMargin, 10);
      expect(minScore, 65);
    });

    test('at most four people are offered', () {
      expect(maxChoices, 4);
    });
  });

  group('exact: the same after folding (I1, I3)', () {
    test('the whole name', () {
      final c = sure(match('Dan Smith', book));
      expect(c.contact.displayName, 'Dan Smith');
      expect(c.score, 100);
      expect(c.kind, MatchKind.exact);
      expect(c.approximate, isFalse);
    });

    test('case, spacing and punctuation', () {
      for (final said in [
        'DAN SMITH',
        '  dan   smith ',
        'Dan, Smith',
        'dan-smith',
      ]) {
        final c = sure(match(said, book));
        expect(c.contact.displayName, 'Dan Smith', reason: said);
        expect(c.score, 100, reason: said);
      }
    });

    test('accents, said without them', () {
      final c = sure(match('jose alvarez', book));
      expect(c.contact.displayName, 'José Alvarez');
      expect(c.score, 100);
    });

    test('accents, written with them', () {
      expect(sure(match('José Alvarez', book)).score, 100);
      // A decomposed e with an acute mark, as some keyboards write it.
      expect(sure(match('Jose\u0301 Alvarez', book)).score, 100);
    });

    test('a saved name with accents, emoji or hidden marks', () {
      final odd = [
        person('Zoë Hart'),
        person('Mum ❤\uFE0F'),
        person('\u{1F48D} Alex Moon \u{1F48D}'),
        person('Da\u200Bn Wells'),
        person('\u202ALee Chen\u202C'),
        person('O’Neill Ford'),
        person('Renée Côté'),
        person('Nin\u0303o Ruiz'),
      ];
      expect(sure(match('zoe hart', odd)).contact.displayName, 'Zoë Hart');
      expect(sure(match('mum', odd)).contact.displayName, 'Mum ❤\uFE0F');
      expect(sure(match('alex moon', odd)).score, 100);
      expect(sure(match('dan wells', odd)).score, 100);
      expect(sure(match('lee chen', odd)).score, 100);
      expect(sure(match('oneill ford', odd)).score, 100);
      expect(sure(match("o'neill ford", odd)).score, 100);
      expect(sure(match('renee cote', odd)).score, 100);
      expect(sure(match('nino ruiz', odd)).score, 100);
    });

    test('the nickname is a name too', () {
      final c = sure(match('maggie', book));
      expect(c.contact.displayName, 'Margaret Hale');
      expect(c.score, 100);
      expect(c.kind, MatchKind.exact);
    });
  });

  group('mother and father words, however the contact is written', () {
    const mother = ['mum', 'mom', 'mother', 'mummy', 'mama', 'ma', 'ibu'];
    const father = ['dad', 'daddy', 'papa', 'father', 'pa', 'ayah', 'bapak'];

    test('every mother word finds a contact saved as any other', () {
      for (final saved in [...mother, 'Mum', 'MOM', 'Mom', 'Ibu', 'Mum.']) {
        final book = [person(saved), person('Dad')];
        for (final said in mother) {
          final m = match(said, book);
          expect(best(m), saved, reason: 'said $said, saved $saved');
          expect(m, isA<SureContact>(), reason: 'said $said, saved $saved');
          expect(
            top(m).kind,
            foldText(said) == foldText(saved)
                ? MatchKind.exact
                : MatchKind.alias,
            reason: '$said / $saved',
          );
        }
      }
    });

    test('every father word finds a contact saved as any other', () {
      for (final saved in [...father, 'Dad', 'DAD', 'Ayah', 'Bapak!']) {
        final book = [person(saved), person('Mum')];
        for (final said in father) {
          expect(best(match(said, book)), saved, reason: '$said / $saved');
        }
      }
    });

    test('trailing punctuation, accents and emoji on the saved name', () {
      for (final saved in [
        'Mum!!',
        'Mum.',
        'Mum \u2764\uFE0F',
        'M\u00FAm',
        '"Mom"',
      ]) {
        expect(best(match('mom', [person(saved)])), saved, reason: saved);
        expect(best(match('ibu', [person(saved)])), saved, reason: saved);
      }
    });

    test('the two families stay apart', () {
      expect(match('ibu', [person('Dad'), person('Ayah')]), isA<NoContact>());
      expect(match('ayah', [person('Mum'), person('Ibu')]), isA<NoContact>());
    });

    test('an alias is a plain match, the prompt is always asked', () {
      final c = sure(match('ibu', [person('Mum')]));
      expect(c.score, 95);
      expect(c.approximate, isFalse);
    });

    test('a contact called exactly that wins over every alias of it', () {
      final book = [
        person('Ibu'),
        person('Amma'),
        person('Mama'),
        person('Mum'),
        person('Mom'),
        person('Dad'),
      ];
      for (final said in ['ibu', 'Ibu', 'IBU.']) {
        final c = sure(match(said, book));
        expect(c.contact.displayName, 'Ibu', reason: said);
        expect(c.kind, MatchKind.exact, reason: said);
      }
      final mama = sure(match('mama', book));
      expect(mama.contact.displayName, 'Mama');
      expect(sure(match('mum', book)).contact.displayName, 'Mum');
    });

    test('aliases apply only when nobody has the name that was said', () {
      final book = [person('Amma'), person('Mama'), person('Dad')];
      final m = match('ibu', book);
      expect(best(m), 'Mama');
      expect(m, isA<SureContact>());
      expect(
        match('ibu', [person('Mama'), person('Mum')]),
        isA<SeveralContacts>(),
      );
    });

    test('several contacts with the very same name still ask', () {
      final book = [person('Ibu'), person('Ibu'), person('Mama')];
      final names = several(
        match('ibu', book),
      ).map((c) => c.contact.displayName).toList();
      expect(names, ['Ibu', 'Ibu']);
    });

    test('a family word inside a longer name is a title or a surname', () {
      for (final saved in ['Ma Wei', 'Ibu Sari', 'Nan Li']) {
        expect(match('mum', [person(saved)]), isA<NoContact>(), reason: saved);
        expect(match('grandma', [person(saved)]), isA<NoContact>());
      }
      for (final saved in ['Pa Chen', 'Bapak Budi']) {
        expect(match('dad', [person(saved)]), isA<NoContact>(), reason: saved);
      }
      final m = match('mum', [person('Ibu Sari'), person('Mom')]);
      expect(sure(m).contact.displayName, 'Mom');
      expect(best(match('sari', [person('Ibu Sari')])), 'Ibu Sari');
    });

    test('a plain family word still finds a longer saved name', () {
      expect(best(match('mother', [person('Mom Cell')])), 'Mom Cell');
      expect(best(match('daddy', [person('Dad Work')])), 'Dad Work');
      expect(best(match('mum', [person('Mum Mobile')])), 'Mum Mobile');
      expect(best(match('nana', [person('Grandma Rose')])), 'Grandma Rose');
    });

    test('two mothers are offered as choices', () {
      final book = [person('Mum'), person('Mom'), person('Dad')];
      final m = match('ibu', book);
      expect(several(m).map((c) => c.contact.displayName).toSet(), {
        'Mum',
        'Mom',
      });
    });
  });

  group('family words and spellings of one name (I2)', () {
    test('mum, mom and mother find each other', () {
      for (final said in ['mom', 'mother', 'mummy', 'mommy', 'mama', 'ma']) {
        final c = sure(match(said, book));
        expect(c.contact.displayName, 'Mum', reason: said);
        expect(c.score, 95, reason: said);
        expect(c.kind, MatchKind.alias, reason: said);
        expect(c.approximate, isFalse, reason: said);
      }
      final mom = [person('Mom')];
      expect(sure(match('mum', mom)).kind, MatchKind.alias);
    });

    test('dad, papa and father find each other', () {
      for (final said in ['daddy', 'papa', 'father', 'pa']) {
        expect(
          sure(match(said, book)).contact.displayName,
          'Dad',
          reason: said,
        );
      }
    });

    test('Mum is not Dad', () {
      expect(sure(match('mum', book)).contact.displayName, 'Mum');
      expect(sure(match('dad', book)).contact.displayName, 'Dad');
    });

    test('Amma is not guessed to be Mum (v1)', () {
      final amma = [person('Amma')];
      expect(match('mum', amma), isA<NoContact>());
      expect(sure(match('amma', amma)).score, 100);
    });

    test('titles and their short forms', () {
      final people = [person('Doctor Reid'), person('Aunt Beatrix')];
      expect(sure(match('dr reid', people)).contact.displayName, 'Doctor Reid');
      expect(best(match('auntie beatrix', people)), 'Aunt Beatrix');
      expect(best(match('aunty', people)), 'Aunt Beatrix');
      final short = [person('Dr Okafor')];
      final c = sure(match('doctor okafor', short));
      expect(c.approximate, isFalse);
      expect(c.score, greaterThanOrEqualTo(95));
    });

    test('a name with several spellings', () {
      final people = [person('Sean Mallory'), person('Mohammed Rafiq')];
      expect(best(match('shaun mallory', people)), 'Sean Mallory');
      expect(best(match('shawn', people)), 'Sean Mallory');
      expect(sure(match('shaun', people)).approximate, isFalse);
      expect(best(match('muhammad rafiq', people)), 'Mohammed Rafiq');
      expect(best(match('mohamed', people)), 'Mohammed Rafiq');
    });
  });

  group('part of a name (I2)', () {
    test('the first name alone', () {
      final c = sure(match('dan', book));
      expect(c.contact.displayName, 'Dan Smith');
      expect(c.kind, MatchKind.part);
      expect(c.approximate, isFalse);
      expect(c.score, inInclusiveRange(85, 99));
    });

    test('the family name alone is less sure', () {
      final c = guess(match('smith', book));
      expect(c.contact.displayName, 'Dan Smith');
      expect(c.kind, MatchKind.part);
      expect(c.score, inInclusiveRange(65, 84));
    });

    test('a title and a name', () {
      expect(sure(match('dr okafor', book)).contact.displayName, 'Dr. Okafor');
      expect(best(match('okafor', book)), 'Dr. Okafor');
    });

    test('the first name of a nickname contact', () {
      expect(
        sure(match('margaret', book)).contact.displayName,
        'Margaret Hale',
      );
    });

    test('more words than the name has is no match', () {
      expect(match('dan smith junior', book), isA<NoContact>());
    });

    test('the same first name twice asks which', () {
      final two = [person('Dan Smith'), person('Dan Jones')];
      final list = several(match('dan', two));
      expect(
        list.map((c) => c.contact.displayName),
        unorderedEquals(['Dan Smith', 'Dan Jones']),
      );
      expect(sure(match('dan smith', two)).contact.displayName, 'Dan Smith');
      expect(sure(match('dan jones', two)).contact.displayName, 'Dan Jones');
    });
  });

  group('typos and sound-alikes (I1)', () {
    test('a typo in a long name', () {
      final c = sure(match('dan smyth', book));
      expect(c.contact.displayName, 'Dan Smith');
      expect(c.approximate, isTrue);
      expect(c.kind, MatchKind.close);
      expect(c.score, inInclusiveRange(65, 99));
      expect(best(match('margeret hale', book)), 'Margaret Hale');
      expect(best(match('beatrix aunt', book)), 'Aunt Beatrix');
      expect(best(match('aunt beatrice', book)), 'Aunt Beatrix');
    });

    test('two letters swapped', () {
      expect(best(match('dna smith', book)), 'Dan Smith');
      expect(best(match('rahlu verma', book)), 'Rahul Verma');
    });

    test('Rahul and Rahool', () {
      final c = top(match('rahool verma', book));
      expect(c.contact.displayName, 'Rahul Verma');
      expect(c.approximate, isTrue);
      expect(c.kind, MatchKind.close);
      expect(c.score, inInclusiveRange(90, 99));
      final first = top(match('rahool', book));
      expect(first.contact.displayName, 'Rahul Verma');
      expect(first.approximate, isTrue);
    });

    test('a single word that sounds the same is 95', () {
      final c = sure(match('rahool', [person('Rahul')]));
      expect(c.score, 95);
      expect(c.approximate, isTrue);
    });

    test('Dan and Don: a different vowel is said as a guess', () {
      final c = top(match('don smith', book));
      expect(c.contact.displayName, 'Dan Smith');
      expect(c.approximate, isTrue);
      expect(c.score, lessThan(100));
      // On its own, a name with another vowel is not a sure match.
      final lone = guess(match('din', [person('Dan')]));
      expect(lone.contact.displayName, 'Dan');
      expect(lone.approximate, isTrue);
      expect(lone.score, lessThan(confidentScore));
      expect(guess(match('don', [person('Dan')])).approximate, isTrue);
    });

    test('Dan and Don both saved: the exact one wins', () {
      final both = [person('Dan'), person('Don')];
      expect(sure(match('dan', both)).contact.displayName, 'Dan');
      expect(sure(match('don', both)).contact.displayName, 'Don');
    });

    test('Rahul and Rahool both saved: both are offered', () {
      final both = [person('Rahul'), person('Rahool')];
      expect(several(match('rahul', both)), hasLength(2));
    });

    test('Sean and Shaun', () {
      final c = sure(match('shaun mallory', book));
      expect(c.contact.displayName, 'Sean Mallory');
      expect(c.approximate, isFalse);
    });

    test('Tamil, Hindi and Arabic names written in English letters', () {
      // typed or heard -> the way it is saved
      const pairs = {
        'rahool': 'Rahul Verma',
        'priyaa nair': 'Priya Nair',
        'sanjai kumar': 'Sanjay Kumar',
        'dipak rao': 'Deepak Rao',
        'ameet shah': 'Amit Shah',
        'geeta devi': 'Gita Devi',
        'laxmi iyer': 'Lakshmi Iyer',
        'kavita raj': 'Kavitha Raj',
        'kartik raja': 'Karthik Raja',
        'sendhil kumaran': 'Senthil Kumaran',
        'sadhya mani': 'Sathya Mani',
        'chenthil nathan': 'Senthil Nathan',
        'muhammad ali': 'Mohammed Ali',
        'mohamad ali': 'Mohammed Ali',
        'hosein ali': 'Hussein Ali',
        'khaled saleh': 'Khalid Saleh',
        'yousef amir': 'Yusuf Amir',
        'ayesha khan': 'Aisha Khan',
        'ahmad zaki': 'Ahmed Zaki',
        'fathima noor': 'Fatima Noor',
        'zeinab farah': 'Zainab Farah',
        'abdulla rashid': 'Abdullah Rashid',
        'wikram singh': 'Vikram Singh',
        'waseem akhtar': 'Wasim Akhtar',
        'qasim ali': 'Kasim Ali',
        'gulam nabi': 'Ghulam Nabi',
        'vijai anand': 'Vijay Anand',
        'suneel gupta': 'Sunil Gupta',
        'shriya rao': 'Shreya Rao',
        'murugun pillai': 'Murugan Pillai',
      };
      for (final MapEntry(key: said, value: saved) in pairs.entries) {
        final people = [person(saved), person('Zed Unrelated'), person('Dan')];
        final m = match(said, people);
        expect(best(m), saved, reason: '"$said" should find $saved, got $m');
      }
    });

    test('a first name alone still finds the transliterated spelling', () {
      final people = [person('Kavitha Raj'), person('Dan')];
      expect(best(match('kavita', people)), 'Kavitha Raj');
      final p2 = [person('Murugan Pillai')];
      expect(best(match('murugun', p2)), 'Murugan Pillai');
    });
  });

  group('a close match is a guess unless it is the same sound (review 5)', () {
    test('one vowel off in a two-word name is a guess, not sure', () {
      for (final (said, saved) in [
        ('tim brown', 'Tom Brown'),
        ('ann lee', 'Ian Lee'),
      ]) {
        final c = guess(match(said, [person(saved)]));
        expect(c.contact.displayName, saved, reason: said);
        expect(c.approximate, isTrue, reason: said);
        expect(c.kind, MatchKind.close, reason: said);
        expect(c.score, inInclusiveRange(65, 84), reason: said);
      }
    });

    test('a typo that does not sound the same is a guess, not sure', () {
      for (final (said, saved) in [
        ('margeret hale', 'Margaret Hale'),
        ('jonathon', 'Jonathan'),
        ('rahlu verma', 'Rahul Verma'),
        ('dna smith', 'Dan Smith'),
      ]) {
        final c = guess(match(said, [person(saved)]));
        expect(c.contact.displayName, saved, reason: said);
        expect(c.approximate, isTrue, reason: said);
        expect(c.score, inInclusiveRange(65, 84), reason: said);
      }
    });

    test('no close score is over 84 unless the sound is the same', () {
      // Sound-alike in one word and exact in the other: the strict key matches,
      // so it is not capped.
      for (final (said, saved) in [
        ('rahool verma', 'Rahul Verma'),
        ('dan smyth', 'Dan Smith'),
        ('sean murphy', 'Sian Murphy'),
      ]) {
        final c = top(match(said, [person(saved)]));
        expect(c.approximate, isTrue, reason: said);
        expect(c.kind, MatchKind.close, reason: said);
        expect(c.score, inInclusiveRange(90, 99), reason: said);
      }
    });

    test('Sean and Sian is the same collision as Rahul and Rahool', () {
      // "ea" and "ia" are both the vowel i in the sound key, so Sean Murphy
      // and Sian Murphy are one sound. It stays flagged approximate, so the
      // question reads "I think you mean". See the README, "known limits".
      final c = sure(match('sean murphy', [person('Sian Murphy')]));
      expect(c.approximate, isTrue);
      expect(c.score, inInclusiveRange(95, 99));
    });

    test('a guess that is clearly the best stays one guess', () {
      final people = [person('Tom Brown'), person('Dan Smith')];
      expect(
        guess(match('tim brown', people)).contact.displayName,
        'Tom Brown',
      );
    });

    test('two close names with the same cap are both offered', () {
      final people = [person('Tom Brown'), person('Tam Brown')];
      expect(several(match('tim brown', people)), hasLength(2));
    });

    test('single words that sound alike reach 95, a known limit', () {
      // Lee, Lia, Leah, Liu and Li are one sound key by the vowel-run rule,
      // as are Ali and Aliyah, Jon and Joan, Sara and Zara, Dean and Dian.
      // They are approximate, so the wording is "I think you mean".
      for (final (said, saved) in [
        ('lee', 'Lia'),
        ('lee', 'Leah'),
        ('lee', 'Liu'),
        ('lee', 'Li'),
        ('ali', 'Aliyah'),
        ('jon', 'Joan'),
        ('sara', 'Zara'),
        ('dean', 'Dian'),
      ]) {
        final c = top(match(said, [person(saved)]));
        expect(c.score, 95, reason: '$said vs $saved');
        expect(c.approximate, isTrue, reason: '$said vs $saved');
      }
    });
  });

  group('a short form of a name: its first letters (review 7)', () {
    test('dan finds Daniel as a guess', () {
      final c = guess(match('dan', [person('Daniel Smith')]));
      expect(c.contact.displayName, 'Daniel Smith');
      expect(c.approximate, isTrue);
      expect(c.kind, MatchKind.close);
      expect(c.score, inInclusiveRange(65, 84));
    });

    test('chris, sam, rob and alex find their long forms', () {
      for (final (said, saved) in [
        ('chris', 'Christopher Nolan'),
        ('sam', 'Samuel Jones'),
        ('rob', 'Robert Brown'),
        ('alex', 'Alexander Wong'),
        ('matt', 'Matthew Perry'),
        ('will', 'William Wallace'),
        ('steph', 'Stephanie Lee'),
      ]) {
        final c = guess(match(said, [person(saved)]));
        expect(c.contact.displayName, saved, reason: said);
        expect(c.approximate, isTrue, reason: said);
        expect(c.score, inInclusiveRange(65, 84), reason: said);
      }
    });

    test('a single-word name is found by its first letters too', () {
      final c = guess(match('dan', [person('Daniel')]));
      expect(c.contact.displayName, 'Daniel');
      expect(c.approximate, isTrue);
    });

    test('ann finds Anna as a guess', () {
      final c = guess(match('ann', [person('Anna Cole')]));
      expect(c.contact.displayName, 'Anna Cole');
      expect(c.approximate, isTrue);
    });

    test('the exact word beats the longer one', () {
      final people = [person('Daniel Smith'), person('Dan Smith')];
      final m = match('dan', people);
      expect(best(m), 'Dan Smith');
      expect(sure(m).kind, MatchKind.part);
      final reversed = match('dan', people.reversed.toList());
      expect(best(reversed), 'Dan Smith');
    });

    test('a short word of two letters never matches the start of a name', () {
      expect(match('jo', [person('Joseph Kim')]), isA<NoContact>());
      expect(match('al', [person('Alan Wu')]), isA<NoContact>());
      expect(match('ed', [person('Edward Hill')]), isA<NoContact>());
      expect(match('di', [person('Diana Ross')]), isA<NoContact>());
    });

    test('the start has to be the start of a word, not the middle', () {
      expect(match('stoph', [person('Christopher Nolan')]), isA<NoContact>());
      expect(match('iel', [person('Daniel Smith')]), isA<NoContact>());
    });

    test('a name that is not near is still nobody', () {
      expect(match('dan', [person('Mary Jones')]), isA<NoContact>());
    });
  });

  group('a name saved in styled letters is still found (review 10)', () {
    String wide(String ascii) => String.fromCharCodes(
      ascii.runes.map((r) => r > 0x20 && r < 0x7F ? r + 0xFEE0 : r),
    );
    // Bold script, capital A at U+1D4D0 and small a at U+1D4EA.
    String script(String ascii) => String.fromCharCodes(
      ascii.runes.map(
        (r) => r >= 0x41 && r <= 0x5A
            ? 0x1D4D0 + r - 0x41
            : r >= 0x61 && r <= 0x7A
            ? 0x1D4EA + r - 0x61
            : r,
      ),
    );

    test('full width letters', () {
      final people = [person(wide('MUM')), person('Dan Smith')];
      final c = sure(match('mum', people));
      expect(c.contact.displayName, wide('MUM'));
      expect(c.score, 100);
      expect(c.kind, MatchKind.exact);
    });

    test('mathematical script letters, with an emoji', () {
      final people = [person('${script('Mum')} ❤'), person('Dan Smith')];
      final c = sure(match('mum', people));
      expect(c.contact.displayName, '${script('Mum')} ❤');
      expect(c.score, 100);
    });

    test('and a name said in them finds the plain contact', () {
      final c = sure(match(script('Dan Smith'), book));
      expect(c.contact.displayName, 'Dan Smith');
      expect(c.score, 100);
    });
  });

  group('no match (I5)', () {
    test('a name that is nobody', () {
      for (final said in [
        'zorblax',
        'xavier',
        'qwerty',
        'tinkerbell',
        'bob',
        'mary',
        'kim',
        'lee',
        'jo',
        'x',
      ]) {
        expect(match(said, book), isA<NoContact>(), reason: said);
      }
    });

    test('no name, emoji only, or digits', () {
      expect(match('', book), isA<NoContact>());
      expect(match('   ', book), isA<NoContact>());
      expect(match('❤\uFE0F', book), isA<NoContact>());
      expect(
        matchContacts(
          const CallRequest(name: '0412 345 678', dialsDigits: true),
          book,
        ),
        isA<NoContact>(),
      );
    });

    test('an empty address book', () {
      expect(match('mum', const []), isA<NoContact>());
    });

    test('a name in another script is not matched in v1 (I3b)', () {
      final tamil = [person('அம்மா')];
      expect(match('amma', tamil), isA<NoContact>());
      expect(match('mum', tamil), isA<NoContact>());
      // ... and it matches itself.
      expect(sure(match('அம்மா', tamil)).score, 100);
    });

    test('a contact with no number cannot be called, so it is not offered', () {
      final nobody = CallContact(
        id: 'n',
        displayName: 'Dan',
        numbers: const [],
      );
      expect(match('dan', [nobody]), isA<NoContact>());
      final withNumber = [nobody, person('Dan Smith')];
      expect(sure(match('dan', withNumber)).contact.displayName, 'Dan Smith');
    });
  });

  group('a bare label after the name', () {
    test('is tried when the whole thing finds nobody', () {
      final r = readCallPhrase('call mum mobile')!;
      final m = matchCall(r, book, homeCountryCode: '61');
      expect(sure(m).contact.displayName, 'Mum');
    });

    test('is not tried when the whole thing finds somebody', () {
      final people = [person('Mum Mobile'), person('Mum')];
      final r = readCallPhrase('call mum mobile')!;
      final m = matchCall(r, people, homeCountryCode: '61');
      expect(sure(m).contact.displayName, 'Mum Mobile');
    });

    test('with no label word it is the same as matchContacts', () {
      final r = readCallPhrase('call dan smith')!;
      expect(
        sure(matchCall(r, book, homeCountryCode: '61')).contact.displayName,
        'Dan Smith',
      );
      expect(
        matchCall(readCallPhrase('call zorblax')!, book),
        isA<NoContact>(),
      );
    });
  });

  group('notes and words in front of a saved name', () {
    test('a note in brackets or after a dash is not part of the name', () {
      final people = [
        person('Dan Smith (plumber)'),
        person('Beatrix Lowe - dentist'),
      ];
      final c = sure(match('dan smith', people));
      expect(c.contact.displayName, 'Dan Smith (plumber)');
      expect(c.score, inInclusiveRange(85, 99));
      expect(best(match('beatrix lowe', people)), 'Beatrix Lowe - dentist');
      expect(best(match('dan smith plumber', people)), 'Dan Smith (plumber)');
    });

    test('my, the and our in a saved name', () {
      final people = [person('My Love'), person('The Dentist')];
      expect(sure(match('love', people)).contact.displayName, 'My Love');
      expect(sure(match('my love', people)).score, 100);
      expect(sure(match('dentist', people)).contact.displayName, 'The Dentist');
      expect(sure(match('the dentist', people)).score, 100);
    });
  });

  group('the one that was meant beats the ones that only contain it', () {
    test('Mum beats Mum Work', () {
      final people = [person('Mum Work'), person('Mum')];
      final c = sure(match('mum', people));
      expect(c.contact.displayName, 'Mum');
      expect(c.kind, MatchKind.exact);
    });

    test('Mum beats Mum (work)', () {
      final people = [person('Mum (work)'), person('Mum')];
      expect(sure(match('mum', people)).contact.displayName, 'Mum');
    });

    test('Dan beats Dan Smith', () {
      final people = [person('Dan Smith'), person('Dan')];
      expect(sure(match('dan', people)).contact.displayName, 'Dan');
    });

    test('with no plain Mum, Mum (home) and Mum (work) are both offered', () {
      final people = [person('Mum (home)'), person('Mum (work)')];
      expect(several(match('mum', people)), hasLength(2));
    });

    test('two that are equally exact are both offered', () {
      final people = [person('Alex Moon'), person('Alex Moon')];
      expect(several(match('alex moon', people)), hasLength(2));
    });

    test('an exact name does not beat a sound-alike that is as good', () {
      final people = [person('Rahul'), person('Rahool')];
      final list = several(match('rahul', people));
      expect(list.first.contact.displayName, 'Rahul');
    });
  });

  group('several people (I6, AC7)', () {
    test('three Johns with different numbers', () {
      final people = [
        person('John Adams', number: '+61 400 000 201'),
        person('John Baker', number: '+61 400 000 202'),
        person('John Chen', number: '+61 400 000 203'),
        person('Dan Smith'),
      ];
      final m = match('john', people);
      final list = several(m);
      expect(list, hasLength(3));
      expect((m as SeveralContacts).total, 3);
      expect(
        list.map((c) => c.contact.displayName),
        unorderedEquals(['John Adams', 'John Baker', 'John Chen']),
      );
    });

    test('more than four are cut to four, and the count is kept', () {
      final people = [
        for (var i = 0; i < 6; i++) person('John ${'ABCDEF'[i]}'),
      ];
      final m = match('john', people) as SeveralContacts;
      expect(m.candidates, hasLength(4));
      expect(m.total, 6);
    });

    test('the best come first', () {
      final people = [
        person('Jon Reed'),
        person('Jonathan Reed'),
        person('Jon'),
      ];
      final m = match('jon', people);
      expect(best(m), 'Jon');
    });

    test('the answer does not depend on the order of the contacts', () {
      final people = [
        person('John Adams'),
        person('John Baker'),
        person('John Chen'),
      ];
      final a = several(
        match('john', people),
      ).map((c) => c.contact.id).toList();
      final b = several(
        match('john', people.reversed.toList()),
      ).map((c) => c.contact.id).toList();
      expect(a, b);
    });
  });

  group('the same number counts once (I6)', () {
    test('a duplicate entry with the number written another way', () {
      final people = [
        person('Dan Smith', number: '+61 400 000 301'),
        person('Dan Smith', number: '0400 000 301'),
      ];
      sure(match('dan smith', people, home: '61'));
      sure(match('dan', people, home: '61'));
    });

    test('a duplicate under another name', () {
      final people = [
        person('Mum Home', number: '0400 000 302'),
        person('Mum (home)', number: '+61 400 000 302'),
      ];
      expect(
        sure(match('mum', people, home: '61')).contact.displayName,
        'Mum (home)',
      );
    });

    test('a duplicate with extra formatting and hidden marks', () {
      final people = [
        person('Dan Smith', number: '(0400) 000-303'),
        person('Dan Smith', number: '\u202A0400 000 303\u202C'),
      ];
      sure(match('dan smith', people, home: '61'));
    });

    test('with no home region the two written ways stay apart', () {
      final people = [
        person('Dan Smith', number: '+61 400 000 304'),
        person('Dan Smith', number: '0400 000 304'),
      ];
      several(match('dan smith', people, home: null));
    });

    test('different numbers are different people', () {
      final people = [
        person('Dan Smith', number: '0400 000 305'),
        person('Dan Smith', number: '0400 000 306'),
      ];
      several(match('dan smith', people, home: '61'));
    });

    test('a contact that has all its numbers elsewhere is dropped', () {
      final home = person(
        'Dan Smith (home)',
        numbers: const [
          ContactPhone(number: '0400 000 307'),
          ContactPhone(number: '02 5550 0307', label: 'Home'),
        ],
      );
      final work = person('Dan Smith (work)', number: '0400 000 307');
      for (final people in [
        [home, work],
        [work, home],
      ]) {
        expect(
          sure(match('dan smith', people, home: '61')).contact.id,
          home.id,
        );
      }
    });

    test('a number that cannot be dialled is never taken for a duplicate', () {
      final people = [
        person('Dan Smith', number: '*21*0400000308#'),
        person('Dan Smith', number: '0400 000 308'),
      ];
      several(match('dan smith', people, home: '61'));
    });
  });

  group('bands (4.1, docs/voice.md "How sure it is")', () {
    test('85 and clear is sure', () {
      expect(classifyMatches([cand(85, MatchKind.part)]), isA<SureContact>());
      expect(classifyMatches([cand(100, MatchKind.exact)]), isA<SureContact>());
    });

    test('84 is a guess', () {
      expect(classifyMatches([cand(84, MatchKind.part)]), isA<GuessContact>());
      expect(classifyMatches([cand(65, MatchKind.part)]), isA<GuessContact>());
    });

    test('under 65 is nothing', () {
      expect(classifyMatches([cand(64, MatchKind.part)]), isA<NoContact>());
      expect(classifyMatches([cand(0, MatchKind.part)]), isA<NoContact>());
      expect(classifyMatches(const []), isA<NoContact>());
    });

    test('ten ahead of the next is sure, nine is not', () {
      expect(
        classifyMatches([
          cand(100, MatchKind.close),
          cand(90, MatchKind.close),
        ]),
        isA<SureContact>(),
      );
      expect(
        classifyMatches([
          cand(100, MatchKind.close),
          cand(91, MatchKind.close),
        ]),
        isA<SeveralContacts>(),
      );
    });

    test('a guess that is clear stays one guess', () {
      expect(
        classifyMatches([cand(80, MatchKind.close), cand(60, MatchKind.close)]),
        isA<GuessContact>(),
      );
      expect(
        classifyMatches([cand(80, MatchKind.close), cand(70, MatchKind.close)]),
        isA<GuessContact>(),
      );
    });

    test('a tie is several, whatever the score', () {
      expect(
        classifyMatches([
          cand(100, MatchKind.exact),
          cand(100, MatchKind.exact),
        ]),
        isA<SeveralContacts>(),
      );
      expect(
        classifyMatches([cand(70, MatchKind.part), cand(70, MatchKind.part)]),
        isA<SeveralContacts>(),
      );
      expect(
        classifyMatches([cand(70, MatchKind.part), cand(66, MatchKind.part)]),
        isA<SeveralContacts>(),
      );
    });

    test('exact is not tied with a name that only contains it', () {
      expect(
        classifyMatches([cand(100, MatchKind.exact), cand(99, MatchKind.part)]),
        isA<SureContact>(),
      );
      expect(
        classifyMatches([
          cand(100, MatchKind.exact),
          cand(95, MatchKind.alias),
        ]),
        isA<SureContact>(),
        reason: 'another word for the name is not the name',
      );
      expect(
        classifyMatches([
          cand(100, MatchKind.exact),
          cand(100, MatchKind.exact),
          cand(95, MatchKind.alias),
        ]),
        isA<SeveralContacts>().having((m) => m.total, 'total', 2),
      );
      expect(
        classifyMatches([
          cand(100, MatchKind.exact),
          cand(95, MatchKind.close),
        ]),
        isA<SeveralContacts>(),
      );
    });

    test('the list is sorted and cut', () {
      final m =
          classifyMatches([
                cand(88, MatchKind.part, 'b'),
                cand(90, MatchKind.part, 'a'),
                cand(89, MatchKind.part, 'c'),
                cand(87, MatchKind.part, 'd'),
                cand(86, MatchKind.part, 'e'),
                cand(40, MatchKind.part, 'z'),
              ])
              as SeveralContacts;
      expect(m.candidates.map((c) => c.score), [90, 89, 88, 87]);
      expect(m.total, 5);
    });

    test(
      'a candidate at or over the bar is sure only when it is the only one',
      () {
        expect(
          classifyMatches([cand(97, MatchKind.part), cand(86, MatchKind.part)]),
          isA<SureContact>(),
        );
      },
    );
  });

  group('a big address book (I12)', () {
    test('finds the one it is asked for among thousands', () {
      const first = [
        'Alba',
        'Brook',
        'Cedar',
        'Dune',
        'Ember',
        'Flint',
        'Grove',
        'Heron',
        'Indigo',
        'Juniper',
        'Kestrel',
        'Lark',
        'Marlow',
        'Nettle',
        'Oriel',
        'Piper',
        'Quill',
        'Rowan',
        'Sable',
        'Thistle',
      ];
      const last = [
        'Ashdown',
        'Birchall',
        'Copeland',
        'Dunmore',
        'Eastwick',
        'Fairlie',
        'Gladwin',
        'Hartley',
        'Ironside',
        'Jessop',
        'Kingsley',
        'Lockhart',
        'Mortimer',
        'Northcott',
        'Overton',
        'Pembroke',
        'Quennell',
        'Radcliffe',
        'Stanhope',
        'Thornbury',
      ];
      final people = <CallContact>[
        for (var i = 0; i < 5000; i++)
          person('${first[i % 20]} ${last[(i ~/ 20) % 20]} ${i ~/ 400}'),
        person('Wren Callaghan'),
      ];
      final watch = Stopwatch()..start();
      final m = match('wren callaghan', people);
      watch.stop();
      expect(sure(m).contact.displayName, 'Wren Callaghan');
      expect(best(match('wrenn calaghan', people)), 'Wren Callaghan');
      // Not a benchmark: a very wide margin that only a slip into
      // something quadratic would break.
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });
  });
}
