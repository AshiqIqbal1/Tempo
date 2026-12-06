import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/call_phrase.dart';
import 'package:tempo/src/calls/fold.dart';

/// [said] is a call sentence for [name] (and [label]).
void expectCall(
  String said, {
  String name = '',
  NumberLabel? label,
  bool digits = false,
}) {
  final r = readCallPhrase(said);
  expect(r, isNotNull, reason: '"$said" should be a call sentence');
  expect(r!.name, name, reason: 'name in "$said"');
  expect(r.label, label, reason: 'label in "$said"');
  expect(r.dialsDigits, digits, reason: 'digits in "$said"');
}

/// [ascii] with every printable ASCII character written full width (U+FF01
/// to U+FF5E). The space stays a plain space. Built from numbers, not typed.
String wide(String ascii) => String.fromCharCodes(
  ascii.runes.map((r) => r > 0x20 && r < 0x7F ? r + 0xFEE0 : r),
);

void expectNotCall(String said) {
  expect(
    readCallPhrase(said),
    isNull,
    reason: '"$said" is not a call sentence',
  );
}

void main() {
  group('call verbs', () {
    test('call, phone, ring and dial', () {
      expectCall('call Mum', name: 'Mum');
      expectCall('phone Dad', name: 'Dad');
      expectCall('ring Dan Smith', name: 'Dan Smith');
      expectCall('dial Aunt May', name: 'Aunt May');
      expectCall('telephone Dan', name: 'Dan');
      expectCall('calling Mum', name: 'Mum');
    });

    test('case, spacing and trailing marks do not matter', () {
      expectCall('CALL MUM', name: 'MUM');
      expectCall('  call   Mum  ', name: 'Mum');
      expectCall('Call Mum.', name: 'Mum');
      expectCall('Call Mum?', name: 'Mum');
      expectCall('call Mum!', name: 'Mum');
      expectCall('call "Mum"', name: 'Mum');
      expectCall('call\tMum', name: 'Mum');
      expectCall('call, Mum', name: 'Mum');
    });

    test('up and back', () {
      expectCall('call up Mum', name: 'Mum');
      expectCall('ring up Dad', name: 'Dad');
      expectCall('phone up Dan', name: 'Dan');
      expectCall('call back Mum', name: 'Mum');
      expectCall('call Mum back', name: 'Mum');
      expectCall('ring Dad up', name: 'Dad');
      expectCall('call Mum again', name: 'Mum');
    });

    test('voice call, phone call', () {
      expectCall('voice call Mum', name: 'Mum');
      expectCall('audio call Dad', name: 'Dad');
      expectCall('phone call Mum', name: 'Mum');
    });

    test('a hyphen between the verb and the name', () {
      expectCall('call-mum', name: 'mum');
      // A piece that holds more than the name is shown folded.
      expectCall('Call-Mum', name: 'mum');
    });

    test('curly apostrophes and quotes, as a phone keyboard writes them', () {
      expectCall('call mum’s mobile', name: 'mum', label: NumberLabel.mobile);
      expectCall('call O’Brien', name: 'O’Brien');
      expectCall('call “Mum”', name: 'Mum');
      expectCall('call ‘Mum’', name: 'Mum');
    });

    test('a name is kept as it was typed', () {
      expectCall('call Dr. Patel', name: 'Dr Patel');
      expectCall('call Jean-Luc', name: 'Jean-Luc');
      expectCall("call O'Brien", name: "O'Brien");
      expectCall('call José', name: 'José');
      expectCall('call Dan Smith!', name: 'Dan Smith');
      expectCall('call Callum', name: 'Callum');
    });
  });

  group('filler', () {
    test('wake words and polite words in front', () {
      expectCall('hey tempo call mum', name: 'mum');
      expectCall('Hey Tempo, call Mum', name: 'Mum');
      expectCall('ok tempo please call mum', name: 'mum');
      expectCall('okay tempo call mum', name: 'mum');
      expectCall('tempo call mum', name: 'mum');
      expectCall('please call mum', name: 'mum');
      expectCall('hey call mum', name: 'mum');
    });

    test('can you, could you, would you', () {
      expectCall('can you call mum', name: 'mum');
      expectCall('could you please call my mum', name: 'mum');
      expectCall('would you call Dad for me please', name: 'Dad');
      expectCall('will you phone dan', name: 'dan');
      expectCall('hey tempo can you please call mum for me', name: 'mum');
    });

    test('can I, may I, go, possibly', () {
      expectCall('can I call Dan', name: 'Dan');
      expectCall('could I ring Dan please', name: 'Dan');
      expectCall('may I phone dad', name: 'dad');
      expectCall('go call mum', name: 'mum');
      expectCall('please could you possibly call mum', name: 'mum');
    });

    test('I want, I need, let me', () {
      expectCall('I want to call Dan', name: 'Dan');
      expectCall("I'd like to call Dan", name: 'Dan');
      expectCall('I would like to ring Dan', name: 'Dan');
      expectCall('I need to call Dan', name: 'Dan');
      expectCall('I wanna call Dan', name: 'Dan');
      expectCall('let me call Dan', name: 'Dan');
      expectCall("let's call Dan", name: 'Dan');
      expectCall('go ahead and call Dan', name: 'Dan');
      expectCall('just call dan', name: 'dan');
      expectCall('try calling dan', name: 'dan');
      expectCall('start calling dan', name: 'dan');
    });

    test('text-speak and hesitation words in front', () {
      expectCall('pls call mum', name: 'mum');
      expectCall('plz call mum', name: 'mum');
      expectCall('so call mum', name: 'mum');
      expectCall('um call mum', name: 'mum');
      expectCall('uh call mum', name: 'mum');
      expectCall('well call mum', name: 'mum');
      expectCall('alright call mum', name: 'mum');
      expectCall('um, so, call mum please', name: 'mum');
      expectCall('hey tempo uh pls call dad', name: 'dad');
    });

    test('would you mind, do you mind', () {
      expectCall('would you mind calling mum', name: 'mum');
      expectCall('do you mind calling mum', name: 'mum');
      expectCall('would you mind giving mum a call', name: 'mum');
      expectCall('do you mind giving mum a call', name: 'mum');
      expectCall('would you mind ringing dad please', name: 'dad');
      expectCall(
        'would you mind calling my mum on her mobile',
        name: 'mum',
        label: NumberLabel.mobile,
      );
    });

    test('try and, help me, do me a favour', () {
      expectCall('try and call mum', name: 'mum');
      expectCall('can you try and call mum', name: 'mum');
      expectCall('help me call mum', name: 'mum');
      expectCall('can you help me phone dad', name: 'dad');
      expectCall('do me a favour and call mum', name: 'mum');
      expectCall('do me a favor and call mum', name: 'mum');
      expectCall('can I get you to call mum', name: 'mum');
      expectCall('could I get you to ring dad', name: 'dad');
    });

    test('I will, I should, I must, I had better, going to', () {
      // The reader folds apostrophes away, so "I'll" is "ill".
      expectCall("i'll call mum", name: 'mum');
      expectCall('I’ll call mum', name: 'mum');
      expectCall('gonna call mum', name: 'mum');
      expectCall("I'm gonna call mum", name: 'mum');
      expectCall('im gonna call mum', name: 'mum');
      expectCall('i should call mum', name: 'mum');
      expectCall('i must call mum', name: 'mum');
      expectCall("I'd better call mum", name: 'mum');
      expectCall('I’d better call mum', name: 'mum');
      expectCall("I'm trying to call mum", name: 'mum');
      expectCall('im trying to call mum', name: 'mum');
    });

    test('the new lead words still need a call after them', () {
      expectNotCall('so');
      expectNotCall('um');
      expectNotCall('pls');
      expectNotCall('would you mind');
      expectNotCall('so play some jazz');
      expectNotCall('well that was nice');
      expectNotCall('i should sleep');
      expectNotCall('help me find a song');
      expectNotCall('would you mind playing jazz');
    });

    test('polite words at the end', () {
      expectCall('call mum please', name: 'mum');
      expectCall('call mum now', name: 'mum');
      expectCall('call mum right now', name: 'mum');
      expectCall('call mum thanks', name: 'mum');
      expectCall('call mum thank you', name: 'mum');
      expectCall('call mum for me', name: 'mum');
      expectCall('call mum for me please', name: 'mum');
      expectCall('call mum tempo', name: 'mum');
      expectCall('call mum if you can', name: 'mum');
    });

    test('on speaker and how fast, at the end', () {
      expectCall('call mum on speaker', name: 'mum');
      expectCall('call mum on speakerphone', name: 'mum');
      expectCall('call mum on loudspeaker', name: 'mum');
      expectCall('call mum on the speaker', name: 'mum');
      expectCall('call mum right away', name: 'mum');
      expectCall('call mum straight away', name: 'mum');
      expectCall('call mum immediately', name: 'mum');
      expectCall('call mum quickly', name: 'mum');
      expectCall('call mum asap', name: 'mum');
      expectCall('call mum on speaker please', name: 'mum');
      expectCall('could you call dad on speaker right now', name: 'dad');
      expectCall(
        'call mum on her mobile on speaker',
        name: 'mum',
        label: NumberLabel.mobile,
      );
    });

    test('a tail word after only a verb is dropped too', () {
      expectCall('call quickly');
      expectCall('call immediately');
      expectCall('call on speaker');
    });
  });

  group('my, the and other words in front of the name', () {
    test('are not part of the name', () {
      expectCall('call my mum', name: 'mum');
      expectCall('call the dentist', name: 'dentist');
      expectCall('call our dad', name: 'dad');
      expectCall('call my love', name: 'love');
    });

    test('a name that is only such a word is not emptied twice', () {
      expectCall('call my', name: '');
    });
  });

  group('labels: which number', () {
    test('on mobile, on cell', () {
      expectCall('call mum on mobile', name: 'mum', label: NumberLabel.mobile);
      expectCall(
        'call mum on her mobile',
        name: 'mum',
        label: NumberLabel.mobile,
      );
      expectCall(
        'call dan on his cell',
        name: 'dan',
        label: NumberLabel.mobile,
      );
      expectCall(
        'call mum on her cell phone',
        name: 'mum',
        label: NumberLabel.mobile,
      );
      expectCall(
        'call mum on the mobile phone',
        name: 'mum',
        label: NumberLabel.mobile,
      );
    });

    test('on work, at work, at the office', () {
      expectCall('call mum on work', name: 'mum', label: NumberLabel.work);
      expectCall('call mum at work', name: 'mum', label: NumberLabel.work);
      expectCall(
        'call mum at the office',
        name: 'mum',
        label: NumberLabel.work,
      );
      expectCall(
        'call mum on the work phone',
        name: 'mum',
        label: NumberLabel.work,
      );
      expectCall(
        'call mum on her work number',
        name: 'mum',
        label: NumberLabel.work,
      );
    });

    test('on home, at home, on the landline', () {
      expectCall('call mum on home', name: 'mum', label: NumberLabel.home);
      expectCall('call mum at home', name: 'mum', label: NumberLabel.home);
      expectCall(
        'call dad on the home line',
        name: 'dad',
        label: NumberLabel.home,
      );
      expectCall(
        'call mum on the landline',
        name: 'mum',
        label: NumberLabel.home,
      );
      expectCall(
        'call mum on her home phone',
        name: 'mum',
        label: NumberLabel.home,
      );
    });

    test('mum\'s mobile', () {
      expectCall("call mum's mobile", name: 'mum', label: NumberLabel.mobile);
      expectCall(
        "call mum's work number",
        name: 'mum',
        label: NumberLabel.work,
      );
      expectCall(
        "call Dan Smith's home phone",
        name: 'Dan Smith',
        label: NumberLabel.home,
      );
    });

    test('the number of someone', () {
      expectCall("dial mum's number", name: 'mum');
      expectCall("call mum's phone", name: 'mum');
      expectCall(
        "call my mum's mobile",
        name: 'mum',
        label: NumberLabel.mobile,
      );
      expectCall("call Dan's mobile", name: 'Dan', label: NumberLabel.mobile);
    });

    test('a bare label after a name that ends in s', () {
      final r = readCallPhrase("call chris' mobile")!;
      expect(r.name, 'chris mobile');
      expect(r.alternative!.name, 'chris');
      expect(r.alternative!.label, NumberLabel.mobile);
    });

    test('a label with filler and a long name', () {
      expectCall(
        'ring Dan Smith on his mobile please',
        name: 'Dan Smith',
        label: NumberLabel.mobile,
      );
      expectCall(
        'hey tempo can you call my mum on her work phone for me',
        name: 'mum',
        label: NumberLabel.work,
      );
    });

    test('a label word alone is a name, not a label', () {
      expectCall('call home', name: 'home');
      expectCall('call work', name: 'work');
      expectCall('call office', name: 'office');
      expectCall('call mobile', name: 'mobile');
    });

    test('on or at followed by something else is part of the name', () {
      expectCall('call mum on a rainy day', name: 'mum on a rainy day');
      expectCall('call dan at the gym', name: 'dan at the gym');
    });

    test('a bare label after the name is tried second', () {
      final r = readCallPhrase('call mum mobile')!;
      expect(r.name, 'mum mobile');
      expect(r.label, isNull);
      expect(r.alternative, isNotNull);
      expect(r.alternative!.name, 'mum');
      expect(r.alternative!.label, NumberLabel.mobile);

      final w = readCallPhrase('call Dan Work')!;
      expect(w.name, 'Dan Work');
      expect(w.alternative!.name, 'Dan');
      expect(w.alternative!.label, NumberLabel.work);
    });

    test('there is no alternative without a name before the label', () {
      expect(readCallPhrase('call home')!.alternative, isNull);
      expect(readCallPhrase('call mum')!.alternative, isNull);
      expect(readCallPhrase('call mum on work')!.alternative, isNull);
    });
  });

  group('other ways to ask for a call (I10)', () {
    test('give someone a call', () {
      expectCall('give mum a call', name: 'mum');
      expectCall('give my mum a ring', name: 'mum');
      expectCall('give Dan a buzz', name: 'Dan');
      expectCall('give Dan Smith a bell', name: 'Dan Smith');
      expectCall('give mum a call back', name: 'mum');
      expectCall(
        'give mum a call on her mobile',
        name: 'mum',
        label: NumberLabel.mobile,
      );
      expectCall('can you give dad a ring please', name: 'dad');
      expectCall('give a call to mum', name: 'mum');
      expectCall('give a ring to my dad', name: 'dad');
    });

    test('give someone a missed call', () {
      expectCall('give mum a missed call', name: 'mum');
      expectCall('give my mum a missed call', name: 'mum');
      expectCall('give a missed call to dad', name: 'dad');
      expectCall('can you give dad a quick missed call', name: 'dad');
    });

    test('get hold of someone, contact someone', () {
      expectCall('get hold of mum', name: 'mum');
      expectCall('get a hold of mum', name: 'mum');
      expectCall('can you get hold of my dad please', name: 'dad');
      expectCall(
        'get hold of mum on her mobile',
        name: 'mum',
        label: NumberLabel.mobile,
      );
      expectCall('contact mum', name: 'mum');
      expectCall('please contact Dan Smith', name: 'Dan Smith');
      expectCall(
        'can you contact my dad on his work phone',
        name: 'dad',
        label: NumberLabel.work,
      );
    });

    test('get someone on the phone', () {
      expectCall('get dad on the phone', name: 'dad');
      expectCall('get Dan on the line', name: 'Dan');
      expectCall('get me dad on the phone', name: 'dad');
      expectCall('get my mum on the phone please', name: 'mum');
      expectCall('get me through to dad', name: 'dad');
      expectCall('put me through to mum', name: 'mum');
      expectCall('connect me to mum', name: 'mum');
      expectCall('connect me with Dan Smith', name: 'Dan Smith');
    });

    test('make a call', () {
      expectCall('make a call to mum', name: 'mum');
      expectCall('make a phone call to Dad', name: 'Dad');
      expectCall('make a quick call to dan', name: 'dan');
      expectCall('place a call to dan', name: 'dan');
      expectCall('start a call with mum', name: 'mum');
      expectCall('I want to make a call to mum', name: 'mum');
      expectCall('phone call to mum', name: 'mum');
      expectCall(
        'make a call with mum on her mobile',
        name: 'mum',
        label: NumberLabel.mobile,
      );
    });
  });

  group('no name (I8)', () {
    test('only a verb', () {
      expectCall('call');
      expectCall('Call.');
      expectCall('call please');
      expectCall('can you call');
      expectCall('hey tempo call');
      expectCall('ring');
      expectCall('dial');
      expectCall('phone');
    });

    test('a call with nobody named', () {
      expectCall('make a call');
      expectCall('place a call');
      expectCall('call back');
      expectCall('call up');
    });

    test('a word that names nobody', () {
      expectCall('call someone');
      expectCall('call somebody');
      expectCall('call him');
      expectCall('call her');
      expectCall('call them');
      expectCall('call anyone');
    });

    test('a half name is just a name', () {
      expectCall('call m', name: 'm');
      expectCall('call da', name: 'da');
    });

    test('a name of only emoji or marks is no name', () {
      expectCall('call ❤\uFE0F');
      expectCall('call ...');
    });
  });

  group('digits are not contacts (I11, Q10)', () {
    test('typed digits', () {
      expectCall('call 0412 345 678', name: '0412 345 678', digits: true);
      expectCall('call +61 412 345 678', name: '+61 412 345 678', digits: true);
      expectCall('dial 555 0100', name: '555 0100', digits: true);
      expectCall('call (02) 5550-0123', name: '(02) 5550-0123', digits: true);
      expectCall('call 911', name: '911', digits: true);
      expectCall('call 000', name: '000', digits: true);
      expectCall(
        'please ring 0412345678 now',
        name: '0412345678',
        digits: true,
      );
    });

    test('spoken digits', () {
      expectCall(
        'call zero four one two three four five six seven eight',
        name: 'zero four one two three four five six seven eight',
        digits: true,
      );
      expectCall(
        'call oh four one two three four five six seven eight',
        name: 'oh four one two three four five six seven eight',
        digits: true,
      );
      expectCall(
        'call plus six one four one two three four five six seven eight',
        name: 'plus six one four one two three four five six seven eight',
        digits: true,
      );
      expectCall('call nine one one', name: 'nine one one', digits: true);
      expectCall('call triple zero', name: 'triple zero', digits: true);
      expectCall('call nine double one', name: 'nine double one', digits: true);
      expectCall(
        'call 04 one two three four five six seven eight',
        name: '04 one two three four five six seven eight',
        digits: true,
      );
    });

    test('a name with a number in it is still a name', () {
      expectCall('call mum 2', name: 'mum 2');
      expectCall('call dan 2', name: 'dan 2');
      expectCall('call 7 eleven', name: '7 eleven');
      expectCall('call seven eleven', name: 'seven eleven');
      expectCall('call one two', name: 'one two');
      expectCall('call 24', name: '24');
      expectCall('call flat 4', name: 'flat 4');
    });
  });

  group('sentences that are not a call (they carry on as before)', () {
    test('music and other commands', () {
      expectNotCall('play call me maybe');
      expectNotCall('Play Call Me Maybe by Carly Rae Jepsen');
      expectNotCall('hey tempo play call me maybe');
      expectNotCall('please play call me maybe');
      expectNotCall('what is playing');
      expectNotCall('pause');
      expectNotCall('next');
      expectNotCall('play some jazz');
      expectNotCall('add this to my road trip playlist');
      expectNotCall('shuffle my music');
      expectNotCall('like this song');
      expectNotCall('tell me a joke');
      expectNotCall('what time is it');
      expectNotCall('queue up come together');
    });

    test('words that only look like a call verb', () {
      expectNotCall('recall mum');
      expectNotCall('caller id');
      expectNotCall('callback');
      expectNotCall('calls');
      expectNotCall('phonetics');
      expectNotCall('ringtone');
      expectNotCall('dialect');
    });

    test('a call verb that is not first', () {
      expectNotCall('I will call you');
      expectNotCall('who should I call');
      expectNotCall('what is the song called');
      expectNotCall('mum said to call');
    });

    test('empty', () {
      expectNotCall('');
      expectNotCall('   ');
      expectNotCall('...');
    });

    test('other things a person might ask that are not plain calls', () {
      expectNotCall('text mum');
      expectNotCall('video call mum');
      expectNotCall('can I speak to mum');
      expectNotCall('talk to mum');
      expectNotCall('I will call mum');
      expectNotCall('stop calling mum');
      expectNotCall('message dad');
      expectNotCall('whatsapp mum');
      expectNotCall('whatsapp call mum');
      expectNotCall('facetime mum');
      expectNotCall('speak to mum');
      expectNotCall('contacts');
    });

    test('dial down, dial up, dial it back are about the volume', () {
      expectNotCall('dial down the volume');
      expectNotCall('dial it down');
      expectNotCall('dial the volume down to 30');
      expectNotCall('dial up the bass');
      expectNotCall('dial it back');
      expectNotCall('dial down');
      expectNotCall('dial volume down');
      expectNotCall('dial back the volume');
      expectNotCall('dialing down the volume');
      expectNotCall('hey tempo please dial it down');
    });

    test('call it, call this, call the playlist are not calls', () {
      expectNotCall('call it Road Trip');
      expectNotCall('call the playlist Road Trip');
      expectNotCall('call this playlist Gym Mix');
      expectNotCall('call my playlist Gym Mix');
      expectNotCall('call that Throwback');
      expectNotCall('call this');
      expectNotCall('call it');
      expectNotCall('hey tempo call it Road Trip');
      expectNotCall('can you call the playlist Gym Mix');
    });

    test('the same words are still names when they are not the whole word', () {
      expectCall('call Italy', name: 'Italy');
      expectCall('call Thatcher', name: 'Thatcher');
      expectCall('call the dentist', name: 'dentist');
      expectCall('call Itzik', name: 'Itzik');
    });

    test('dial up alone and dial with a name are still calls', () {
      expectCall('dial up');
      expectCall('dial back');
      expectCall('dial');
      expectCall('dial mum', name: 'mum');
      expectCall("dial mum's number", name: 'mum');
      expectCall('dial Aunt May', name: 'Aunt May');
      expectCall('dialing dad', name: 'dad');
      expectCall('dial dad up', name: 'dad');
    });
  });

  group('a sentence that starts with call is never sent on (Q4)', () {
    test('call me maybe is read as a call to "me maybe"', () {
      // It finds no contact, so the person is told so and nothing is sent.
      expectCall('call me maybe', name: 'me maybe');
      expectCall('call of duty soundtrack', name: 'of duty soundtrack');
    });

    test('call it a night is deliberately not a call', () {
      // This is one of the two deliberate exceptions to Q4: a name that
      // starts with it, this or that, or with "the playlist", is naming a
      // thing, not asking for a contact, so it goes on to the assistant. It
      // used to be read as a call to "it a night".
      expectNotCall('call it a night');
      expectNotCall("let's call it a night");
    });

    test('a long sentence still counts', () {
      expectCall(
        'call me when you are done with the album by queen',
        name: 'me when you are done with the album by queen',
      );
    });
  });

  group('full width letters (Q9: the keyboard of another language)', () {
    test('a sentence typed in full width letters is a call', () {
      // The name is kept as typed; matching folds it to plain letters.
      final r = readCallPhrase('${wide('CALL')} ${wide('mum')}')!;
      expect(r.name, wide('mum'));
      expect(foldText(r.name), 'mum');
      expect(readCallPhrase(wide('CALL MUM'))!.name, wide('MUM'));
      expect(
        readCallPhrase(
          '${wide('call')}${String.fromCharCode(0x3000)}${wide('mum')}',
        )!.name,
        wide('mum'),
      );
    });

    test('full width filler and label words are read too', () {
      final r = readCallPhrase(
        '${wide('pls')} ${wide('call')} ${wide('mum')} ${wide('on')} ${wide('mobile')}',
      )!;
      expect(foldText(r.name), 'mum');
      expect(r.label, NumberLabel.mobile);
    });

    test('a full width sentence that is not a call is still not one', () {
      expectNotCall(wide('play jazz'));
    });
  });

  group('CallRequest', () {
    test('has a name or has not', () {
      expect(const CallRequest(name: 'mum').hasName, isTrue);
      expect(const CallRequest().hasName, isFalse);
      expect(const CallRequest(name: '').hasName, isFalse);
    });
  });
}
