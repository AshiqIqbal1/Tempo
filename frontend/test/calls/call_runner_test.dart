import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/calls/call_phrase.dart';
import 'package:tempo/src/calls/call_prompt.dart';
import 'package:tempo/src/calls/call_runner.dart';
import 'package:tempo/src/calls/contacts_port.dart';
import 'package:tempo/src/calls/dialer_port.dart';

import 'fake_calls.dart';

class _LogDialer extends FakeDialer {
  _LogDialer(this.log);

  final List<String> log;

  @override
  Future<void> dial(String number) async {
    log.add('dial');
    await super.dial(number);
  }

  @override
  Future<void> callDirect(String number) async {
    log.add('direct');
    await super.callDirect(number);
  }
}

class _Rig {
  _Rig({
    ContactsStatus status = ContactsStatus.granted,
    List<ContactEntry>? contacts,
  }) {
    this.contacts = FakeContacts(status, list: contacts ?? phoneBook);
    dialer = _LogDialer(log);
    runner = CallRunner(
      contacts: this.contacts,
      dialer: dialer,
      pauseMusic: () async {
        if (!playing) return false;
        log.add('pause');
        playing = false;
        return true;
      },
      resumeMusic: () async {
        log.add('resume');
        playing = true;
      },
      promptRefused: () => refused,
      markRefused: () => refused = true,
      placeDirectly: () => direct,
      phoneAsked: () => phoneAsked,
      markPhoneAsked: () => phoneAsked = true,
      readTimeout: const Duration(milliseconds: 80),
    );
  }

  late final FakeContacts contacts;
  late final _LogDialer dialer;
  late final CallRunner runner;
  final log = <String>[];
  bool playing = false;
  bool refused = false;

  /// The Settings switch "Place calls without opening the phone app".
  bool direct = false;

  /// Whether the Phone permission has been explained and asked before.
  bool phoneAsked = false;

  Future<CallOutcome?> say(String sentence, {int messageId = 7}) {
    final request = readCallPhrase(sentence)!;
    return runner.start(request, messageId: messageId);
  }

  CallPrompt get prompt => runner.prompt!;
}

void main() {
  group('what is said before anything is read', () {
    test('digits are refused and nothing on the phone is asked', () async {
      final r = _Rig();
      final out = (await r.say('call 0412 345 678'))!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, 'I can only call people in your contacts.');
      expect(r.contacts.statusChecks, 0);
      expect(r.dialer.placeChecks, 0);
      expect(r.runner.prompt, isNull);
    });

    test('no name asks who and waits for the name', () async {
      final r = _Rig();
      final out = (await r.say('call'))!;
      expect(out.end, CallEnd.asks);
      expect(out.line, 'Who should I call?');
      expect(out.prompt, isA<CallWho>());
      expect(out.prompt!.messageId, 7);
      expect(r.contacts.statusChecks, 0);
      expect(r.runner.prompt, same(out.prompt));
    });

    test('a phone that cannot place calls says so before Contacts', () async {
      final r = _Rig(status: ContactsStatus.denied);
      r.dialer.canCall = false;
      final out = (await r.say('call Mum'))!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, "This phone can't place calls.");
      expect(r.contacts.statusChecks, 0);
      expect(r.contacts.requests, 0);
      expect(r.contacts.reads, 0);
      expect(r.runner.prompt, isNull);
    });
  });

  group('one person, one number', () {
    test('asks "Call Mum, mobile?" with who, label and number', () async {
      final r = _Rig();
      final out = (await r.say('call Mum'))!;
      expect(out.end, CallEnd.asks);
      expect(out.line, 'Call Mum, mobile?');
      final p = out.prompt as CallConfirm;
      expect(p.name, 'Mum');
      expect(p.label, 'Mobile');
      expect(p.number, '0400 000 111');
      expect(p.international, isFalse);
      expect(p.guess, isFalse);
      expect(p.messageId, 7);
      expect(p.line, out.line);
      expect(r.runner.prompt, same(p));
      expect(r.dialer.dialed, isEmpty);
      expect(r.log, isEmpty);
    });

    test('nothing is dialed or paused until it is confirmed', () async {
      final r = _Rig()..playing = true;
      await r.say('call Mum');
      expect(r.dialer.dialed, isEmpty);
      expect(r.log, isEmpty);
      expect(r.playing, isTrue);
    });

    test('the label that was said picks the number', () async {
      final r = _Rig();
      final out = (await r.say('call Mum on work'))!;
      final p = out.prompt as CallConfirm;
      expect(p.label, 'Work');
      expect(p.number, '02 5550 0113');
      expect(out.line, 'Call Mum, work?');
    });

    test('a number with no label is asked without one', () async {
      final r = _Rig();
      final out = (await r.say('call John Baker'))!;
      expect(out.line, 'Call John Baker?');
      expect((out.prompt as CallConfirm).label, isNull);
    });

    test('an international number is said and shown', () async {
      final r = _Rig();
      r.dialer.region = 'AU';
      final out = (await r.say('call Aunt Beatrix'))!;
      final p = out.prompt as CallConfirm;
      expect(p.international, isTrue);
      expect(out.line, 'Call Aunt Beatrix, mobile, international number?');
    });

    test('a number in the home country is not international', () async {
      final r = _Rig();
      r.dialer.region = 'AU';
      final out = (await r.say('call Dad'))!;
      expect((out.prompt as CallConfirm).international, isFalse);
    });

    test('a phone that cannot name its country flags every + number', () async {
      final r = _Rig();
      r.dialer.region = null;
      final out = (await r.say('call Dad'))!;
      expect((out.prompt as CallConfirm).international, isTrue);
    });

    test('a guess says what was heard and still asks', () async {
      final r = _Rig();
      final out = (await r.say('call Don'))!;
      expect(out.end, CallEnd.asks);
      final p = out.prompt as CallConfirm;
      expect(p.guess, isTrue);
      expect(p.name, 'Dan Smith');
      expect(p.heard, 'Don');
      expect(
        out.line,
        'I heard "Don". I think you mean Dan Smith, mobile. Call them?',
      );
    });

    test('a name that is exactly what was said is not a guess', () async {
      final r = _Rig();
      final out = (await r.say('call Dan Smith'))!;
      expect((out.prompt as CallConfirm).guess, isFalse);
    });

    test('the number is never in the line', () async {
      final r = _Rig();
      for (final who in ['Mum', 'Dad', 'Aunt Beatrix', 'Don']) {
        final out = (await r.say('call $who'))!;
        expect(out.line, isNot(matches(RegExp(r'\d'))), reason: who);
      }
    });
  });

  group('no match', () {
    test('says it could not find them and offers nothing to dial', () async {
      final r = _Rig();
      final out = (await r.say('call Zorblax'))!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, "I couldn't find Zorblax in your contacts.");
      expect(r.runner.prompt, isNull);
      expect(r.dialer.dialed, isEmpty);
    });

    test('"call me maybe" finds nobody and stays on the phone', () async {
      final r = _Rig();
      final out = (await r.say('call me maybe'))!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, "I couldn't find me maybe in your contacts.");
    });

    test('an empty phone phoneBook finds nobody', () async {
      final r = _Rig(contacts: const []);
      final out = (await r.say('call Mum'))!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, "I couldn't find Mum in your contacts.");
    });
  });

  group('several people', () {
    test('become choices with a name, a label and a masked number', () async {
      final r = _Rig();
      final out = (await r.say('call John'))!;
      expect(out.end, CallEnd.asks);
      expect(out.line, 'Which John do you mean?');
      final p = out.prompt as CallChoose;
      expect(p.forNumbers, isFalse);
      expect(
        p.options.map((o) => o.name),
        unorderedEquals(['John Adams', 'John Baker', 'John Chen']),
      );
      expect(p.options.map((o) => o.index), [0, 1, 2]);
      final ends = {for (final o in p.options) o.name: o.maskedNumber};
      expect(ends, {
        'John Adams': '•••• 0131',
        'John Baker': '•••• 0132',
        'John Chen': '•••• 0133',
      });
      for (final o in p.options) {
        expect(o.maskedNumber, isNot(contains('0400')));
      }
      expect(r.dialer.dialed, isEmpty);
    });

    test('the first sentence dials nothing', () async {
      final r = _Rig()..playing = true;
      await r.say('call John');
      expect(r.log, isEmpty);
      expect(r.playing, isTrue);
    });

    test('a tap on a card is the confirmation and hands off', () async {
      final r = _Rig();
      final first = (await r.say('call John'))!;
      final p = first.prompt as CallChoose;
      final at = p.options.indexWhere((o) => o.name == 'John Baker');
      final out = (await r.runner.choose(p.id, at, messageId: 7))!;
      expect(out.end, CallEnd.opened);
      expect(out.name, 'John Baker');
      expect(r.dialer.dialed, ['0400000132']);
      expect(r.runner.prompt, isNull);
    });

    test('a choice that is spoken still asks yes or no', () async {
      final r = _Rig();
      final first = (await r.say('call John'))!;
      final p = first.prompt as CallChoose;
      final at = p.options.indexWhere((o) => o.name == 'John Chen');
      final out = (await r.runner.choose(
        p.id,
        at,
        thenConfirm: true,
        messageId: 7,
      ))!;
      expect(out.end, CallEnd.asks);
      expect(out.line, 'Call John Chen?');
      final confirm = out.prompt as CallConfirm;
      expect(confirm.guess, isFalse);
      expect(r.dialer.dialed, isEmpty);
      final done = (await r.runner.confirm(confirm.id))!;
      expect(done.end, CallEnd.opened);
      expect(r.dialer.dialed, ['0400000133']);
    });

    test('a card that is not there does nothing', () async {
      final r = _Rig();
      final first = (await r.say('call John'))!;
      final p = first.prompt as CallChoose;
      expect(await r.runner.choose(p.id, 3, messageId: 7), isNull);
      expect(await r.runner.choose(p.id, -1, messageId: 7), isNull);
      expect(await r.runner.choose(p.id + 1, 0, messageId: 7), isNull);
      expect(r.dialer.dialed, isEmpty);
      // The question is still there to answer.
      expect(r.runner.prompt, same(p));
    });

    test('the same number saved under two names is one person', () async {
      final r = _Rig(
        contacts: [
          contactEntry('John Adams', const [
            ContactNumber(number: '0400 000 131'),
          ]),
          contactEntry('John Adams (work)', const [
            ContactNumber(number: '+61 400 000 131'),
          ]),
        ],
      );
      final out = (await r.say('call John'))!;
      expect(out.prompt, isA<CallConfirm>());
    });

    test('people with no number that can be dialed are left out', () async {
      final r = _Rig(
        contacts: [
          contactEntry('John Adams', const [
            ContactNumber(number: '0400 000 131'),
          ]),
          contactEntry('John Baker', const [
            ContactNumber(number: '#31#0400000132'),
          ]),
        ],
      );
      final out = (await r.say('call John'))!;
      // Only one of them can be called, but it is not a sure match.
      final p = out.prompt as CallConfirm;
      expect(p.name, 'John Adams');
      expect(p.guess, isTrue);
    });
  });

  group('several numbers', () {
    test('asks which number and names the choices', () async {
      final r = _Rig();
      final out = (await r.say('call Priya'))!;
      expect(out.end, CallEnd.asks);
      expect(out.line, 'Which number for Priya: work or home?');
      final p = out.prompt as CallChoose;
      expect(p.forNumbers, isTrue);
      expect(p.options.map((o) => o.label), ['Work', 'Home']);
      expect(p.options.map((o) => o.name), ['Priya', 'Priya']);
      expect(p.options.first.maskedNumber, '•••• 0171');
    });

    test('a tap on a number hands off with that number', () async {
      final r = _Rig();
      final p = (await r.say('call Priya'))!.prompt as CallChoose;
      final out = (await r.runner.choose(p.id, 1, messageId: 7))!;
      expect(out.end, CallEnd.opened);
      expect(r.dialer.dialed, ['0400000172']);
    });

    test(
      'two numbers with the same label are told apart by their end',
      () async {
        final r = _Rig();
        final out = (await r.say('call Sam Lee'))!;
        expect(
          out.line,
          'Which number for Sam Lee: number ending 0161 or number ending 0162?',
        );
      },
    );

    test('a label with no number lists what there is', () async {
      final r = _Rig();
      final out = (await r.say('call Priya on mobile'))!;
      expect(out.end, CallEnd.asks);
      expect(
        out.line,
        "I couldn't find a mobile number for Priya. Which one: work or home?",
      );
      expect(out.prompt, isA<CallChoose>());
    });

    test(
      'a label with no number and only one number just asks to call',
      () async {
        final r = _Rig();
        final out = (await r.say('call Dad on work'))!;
        expect(out.end, CallEnd.asks);
        expect(
          out.line,
          "I couldn't find a work number for Dad. Call Dad, mobile?",
        );
        expect((out.prompt as CallConfirm).label, 'Mobile');
      },
    );

    test('a number that is a phone code is refused', () async {
      final r = _Rig();
      final out = (await r.say('call Dr Okafor'))!;
      expect(out.end, CallEnd.stopped);
      expect(
        out.line,
        "That number has characters the phone treats as codes, so I won't dial it.",
      );
      expect(r.dialer.dialed, isEmpty);
    });

    test('a number that cannot be read has no dialable number', () async {
      final r = _Rig(
        contacts: [
          contactEntry('Mum', const [
            ContactNumber(number: '12', label: 'Mobile'),
          ]),
        ],
      );
      final out = (await r.say('call Mum'))!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, "I can't find a number I can dial for Mum.");
    });
  });

  group('the Contacts permission', () {
    test('never asked: explains first and does not ask yet', () async {
      final r = _Rig(status: ContactsStatus.denied);
      final out = (await r.say('call Mum'))!;
      expect(out.end, CallEnd.asks);
      expect(
        out.line,
        'To call someone I need to look in your contacts. '
        'They stay on this phone.',
      );
      expect(out.prompt, isA<CallExplain>());
      expect(r.contacts.requests, 0);
      expect(r.contacts.reads, 0);
      expect(r.refused, isFalse);
    });

    test(
      'allowed after the explanation: carries on with the same call',
      () async {
        final r = _Rig(status: ContactsStatus.denied);
        final explain = (await r.say('call Mum'))!.prompt as CallExplain;
        final out = (await r.runner.continueCall(explain.id, messageId: 7))!;
        expect(r.contacts.requests, 1);
        expect(out.end, CallEnd.asks);
        expect(out.line, 'Call Mum, mobile?');
        expect(out.prompt, isA<CallConfirm>());
        expect(out.prompt!.messageId, 7);
      },
    );

    test(
      'refused: says Contacts is off, offers Settings, is not asked again',
      () async {
        final r = _Rig(status: ContactsStatus.denied)
          ..contacts.answer = ContactsStatus.denied;
        final explain = (await r.say('call Mum'))!.prompt as CallExplain;
        final out = (await r.runner.continueCall(explain.id, messageId: 7))!;
        expect(out.end, CallEnd.asks);
        expect(
          out.line,
          'Contacts is off. Turn it on in Settings to call people.',
        );
        expect(out.prompt, isA<CallContactsOff>());
        expect(r.refused, isTrue);
        expect(r.contacts.reads, 0);

        // The same run: no explanation, no prompt, straight to the Settings line.
        final again = (await r.say('call Mum'))!;
        expect(again.prompt, isA<CallContactsOff>());
        expect(r.contacts.requests, 1);
      },
    );

    test('refused with "don\'t ask again" is the same', () async {
      final r = _Rig(status: ContactsStatus.denied)
        ..contacts.answer = ContactsStatus.permanentlyDenied;
      final explain = (await r.say('call Mum'))!.prompt as CallExplain;
      final out = (await r.runner.continueCall(explain.id, messageId: 7))!;
      expect(out.prompt, isA<CallContactsOff>());
      expect(r.refused, isTrue);
    });

    test('permanently denied before the first ask goes to Settings', () async {
      final r = _Rig(status: ContactsStatus.permanentlyDenied);
      final out = (await r.say('call Mum'))!;
      expect(out.end, CallEnd.asks);
      expect(out.prompt, isA<CallContactsOff>());
      expect(
        out.line,
        'Contacts is off. Turn it on in Settings to call people.',
      );
      expect(r.contacts.requests, 0);
      expect(r.contacts.reads, 0);
    });

    test(
      'Open settings opens the phone settings and closes the prompt',
      () async {
        final r = _Rig(status: ContactsStatus.permanentlyDenied);
        final off = (await r.say('call Mum'))!.prompt as CallContactsOff;
        expect(await r.runner.openSettings(off.id), isTrue);
        expect(r.contacts.settingsOpened, 1);
        expect(r.runner.prompt, isNull);
        expect(await r.runner.openSettings(off.id), isFalse);
        expect(r.contacts.settingsOpened, 1);
      },
    );

    test(
      'the status is checked on every command, so a revoke is seen',
      () async {
        final r = _Rig();
        expect((await r.say('call Mum'))!.prompt, isA<CallConfirm>());
        expect(r.contacts.statusChecks, 1);
        // Android resets the permission of an app that is not used.
        r.contacts.current = ContactsStatus.denied;
        final out = (await r.say('call Mum'))!;
        expect(r.contacts.statusChecks, 2);
        expect(out.prompt, isA<CallExplain>());
        expect(r.contacts.reads, 1);
      },
    );

    test(
      'revoked while the contacts are being read goes back to the flow',
      () async {
        final r = _Rig();
        r.contacts.readError = const ContactsUnreadable();
        r.contacts.readGate = Completer<void>();
        final pending = r.say('call Mum');
        await Future<void>.delayed(Duration.zero);
        r.contacts.current = ContactsStatus.denied;
        r.contacts.readGate!.complete();
        final out = (await pending)!;
        expect(out.prompt, isA<CallExplain>());
      },
    );

    test('Cancel on the explanation asks nothing', () async {
      final r = _Rig(status: ContactsStatus.denied);
      final explain = (await r.say('call Mum'))!.prompt as CallExplain;
      final out = r.runner.cancel()!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, "Okay, I won't look in your contacts.");
      expect(r.contacts.requests, 0);
      expect(await r.runner.continueCall(explain.id, messageId: 7), isNull);
      expect(r.contacts.requests, 0);
    });
  });

  group('reading the contacts goes wrong', () {
    test('a failed read says so', () async {
      final r = _Rig();
      r.contacts.readError = const ContactsUnreadable();
      final out = (await r.say('call Mum'))!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, "I couldn't read your contacts.");
      expect(r.dialer.dialed, isEmpty);
    });

    test('any error from the read is the same plain sentence', () async {
      final r = _Rig();
      r.contacts.readError = StateError('Mum 0400 000 111 exploded');
      final out = (await r.say('call Mum'))!;
      expect(out.line, "I couldn't read your contacts.");
      expect(out.line, isNot(contains('Mum')));
      expect(out.line, isNot(contains('0400')));
    });

    test('a slow read gives up after the time allowed', () async {
      final r = _Rig();
      r.contacts.readGate = Completer<void>();
      final out = (await r.say('call Mum'))!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, "I couldn't read your contacts.");
    });

    test('a status that cannot be read is the same sentence', () async {
      final r = _Rig();
      final broken = _BrokenStatus();
      final runner = CallRunner(
        contacts: broken,
        dialer: FakeDialer(),
        pauseMusic: () async => false,
        resumeMusic: () async {},
        promptRefused: () => false,
        markRefused: () {},
      );
      final out = (await runner.start(
        readCallPhrase('call Mum')!,
        messageId: 1,
      ))!;
      expect(out.line, "I couldn't read your contacts.");
      expect(r.dialer.dialed, isEmpty);
    });
  });

  group('handing off to the dialer', () {
    test('pauses the music, then opens the dialer with the number', () async {
      final r = _Rig()..playing = true;
      final p = (await r.say('call Mum'))!.prompt as CallConfirm;
      final out = (await r.runner.confirm(p.id))!;
      expect(out.end, CallEnd.opened);
      expect(out.name, 'Mum');
      expect(out.line, 'Opened the phone app for Mum.');
      expect(r.log, ['pause', 'dial']);
      expect(r.dialer.dialed, ['0400000111']);
      expect(r.playing, isFalse);
      expect(r.runner.prompt, isNull);
    });

    test('music that is not playing is left alone', () async {
      final r = _Rig();
      final p = (await r.say('call Mum'))!.prompt as CallConfirm;
      await r.runner.confirm(p.id);
      expect(r.log, ['dial']);
    });

    test('only digits and a plus are handed over', () async {
      final r = _Rig();
      final p = (await r.say('call Dad'))!.prompt as CallConfirm;
      await r.runner.confirm(p.id);
      expect(r.dialer.dialed, ['+61400000121']);
      expect(r.dialer.dialed.single, matches(RegExp(r'^\+?[0-9]+$')));
    });

    test('a double confirm hands off once', () async {
      final r = _Rig()..playing = true;
      final p = (await r.say('call Mum'))!.prompt as CallConfirm;
      final both = await Future.wait([
        r.runner.confirm(p.id),
        r.runner.confirm(p.id),
      ]);
      expect(both.where((o) => o != null), hasLength(1));
      expect(r.dialer.dialed, hasLength(1));
      expect(r.log, ['pause', 'dial']);
      expect(await r.runner.confirm(p.id), isNull);
      expect(r.dialer.dialed, hasLength(1));
    });

    test('an old prompt cannot confirm a newer one', () async {
      final r = _Rig();
      final old = (await r.say('call Mum'))!.prompt as CallConfirm;
      final fresh = (await r.say('call Dad'))!.prompt as CallConfirm;
      expect(fresh.id, isNot(old.id));
      expect(await r.runner.confirm(old.id), isNull);
      expect(r.dialer.dialed, isEmpty);
      final out = (await r.runner.confirm(fresh.id))!;
      expect(out.end, CallEnd.opened);
      expect(r.dialer.dialed, ['+61400000121']);
    });

    test('an id that was never given confirms nothing', () async {
      final r = _Rig();
      await r.say('call Mum');
      expect(await r.runner.confirm(9999), isNull);
      expect(r.dialer.dialed, isEmpty);
    });

    test('a question that is not a Call cannot be confirmed', () async {
      final r = _Rig();
      final choose = (await r.say('call John'))!.prompt as CallChoose;
      expect(await r.runner.confirm(choose.id), isNull);
      expect(r.dialer.dialed, isEmpty);
    });

    test(
      'a dialer that will not open says so and gives the music back',
      () async {
        final r = _Rig()..playing = true;
        r.dialer.dialError = const DialerUnavailable();
        final p = (await r.say('call Mum'))!.prompt as CallConfirm;
        final out = (await r.runner.confirm(p.id))!;
        expect(out.end, CallEnd.stopped);
        expect(out.line, "I couldn't open the phone app.");
        expect(r.log, ['pause', 'dial', 'resume']);
        expect(r.playing, isTrue);
        expect(r.runner.prompt, isNull);
      },
    );

    test('a failure with nothing paused resumes nothing', () async {
      final r = _Rig();
      r.dialer.dialError = const DialerUnavailable();
      final p = (await r.say('call Mum'))!.prompt as CallConfirm;
      await r.runner.confirm(p.id);
      expect(r.log, ['dial']);
    });

    test('any error from the dialer is the same plain sentence', () async {
      final r = _Rig();
      r.dialer.dialError = StateError('0400 000 111 for Mum');
      final p = (await r.say('call Mum'))!.prompt as CallConfirm;
      final out = (await r.runner.confirm(p.id))!;
      expect(out.line, "I couldn't open the phone app.");
    });

    test('music that cannot be paused does not stop the call', () async {
      final r = _Rig();
      final runner = CallRunner(
        contacts: r.contacts,
        dialer: r.dialer,
        pauseMusic: () async => throw StateError('player gone'),
        resumeMusic: () async {},
        promptRefused: () => false,
        markRefused: () {},
      );
      final p =
          (await runner.start(
                readCallPhrase('call Mum')!,
                messageId: 1,
              ))!.prompt
              as CallConfirm;
      final out = (await runner.confirm(p.id))!;
      expect(out.end, CallEnd.opened);
      expect(r.dialer.dialed, ['0400000111']);
    });
  });

  group('cancelling', () {
    test('touches nothing: no dial, no pause', () async {
      final r = _Rig()..playing = true;
      await r.say('call Mum');
      final out = r.runner.cancel()!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, "Okay, I won't call Mum.");
      expect(r.log, isEmpty);
      expect(r.dialer.dialed, isEmpty);
      expect(r.playing, isTrue);
      expect(r.runner.prompt, isNull);
    });

    test('a cancelled prompt cannot be confirmed afterwards', () async {
      final r = _Rig();
      final p = (await r.say('call Mum'))!.prompt as CallConfirm;
      r.runner.cancel();
      expect(await r.runner.confirm(p.id), isNull);
      expect(r.dialer.dialed, isEmpty);
    });

    test('with nothing waiting there is nothing to cancel', () {
      final r = _Rig();
      expect(r.runner.cancel(), isNull);
    });

    test('cancelling a choice or a Settings offer says Okay', () async {
      final r = _Rig();
      await r.say('call John');
      expect(r.runner.cancel()!.line, 'Okay.');
      final off = _Rig(status: ContactsStatus.permanentlyDenied);
      await off.say('call Mum');
      expect(off.runner.cancel()!.line, 'Okay.');
    });
  });

  group('starting over and being abandoned', () {
    test('a new call replaces the one that was waiting', () async {
      final r = _Rig();
      final old = (await r.say('call Mum'))!.prompt as CallConfirm;
      await r.say('call Dad');
      expect(await r.runner.confirm(old.id), isNull);
      expect(r.dialer.dialed, isEmpty);
    });

    test('reset drops the question without a word', () async {
      final r = _Rig();
      final p = (await r.say('call Mum'))!.prompt as CallConfirm;
      r.runner.reset();
      expect(r.runner.prompt, isNull);
      expect(await r.runner.confirm(p.id), isNull);
      expect(r.dialer.dialed, isEmpty);
    });

    test('reset while the contacts are read dials and shows nothing', () async {
      final r = _Rig();
      r.contacts.readGate = Completer<void>();
      final pending = r.say('call Mum');
      await Future<void>.delayed(Duration.zero);
      r.runner.reset();
      r.contacts.readGate!.complete();
      expect(await pending, isNull);
      expect(r.runner.prompt, isNull);
      expect(r.dialer.dialed, isEmpty);
    });

    test(
      'reset while the music is paused does not dial and gives it back',
      () async {
        final r = _Rig()..playing = true;
        final gate = Completer<void>();
        final runner = CallRunner(
          contacts: r.contacts,
          dialer: r.dialer,
          pauseMusic: () async {
            await gate.future;
            r.log.add('pause');
            r.playing = false;
            return true;
          },
          resumeMusic: () async {
            r.log.add('resume');
            r.playing = true;
          },
          promptRefused: () => false,
          markRefused: () {},
        );
        final p =
            (await runner.start(
                  readCallPhrase('call Mum')!,
                  messageId: 1,
                ))!.prompt
                as CallConfirm;
        final pending = runner.confirm(p.id);
        await Future<void>.delayed(Duration.zero);
        runner.reset();
        gate.complete();
        expect(await pending, isNull);
        expect(r.dialer.dialed, isEmpty);
        expect(r.log, ['pause', 'resume']);
      },
    );
  });

  group('the name after "Who should I call?"', () {
    Future<CallWho> asked(_Rig r) async =>
        (await r.say('call'))!.prompt as CallWho;

    test('a name carries on as a call', () async {
      final r = _Rig();
      final who = await asked(r);
      final out = (await r.runner.continueWho(
        who.id,
        readCallPhrase('call Mum on work')!,
        messageId: 9,
      ))!;
      expect(out.end, CallEnd.asks);
      expect(out.line, 'Call Mum, work?');
      expect(out.prompt!.messageId, 9);
      expect(r.dialer.dialed, isEmpty);
    });

    test('a name nobody has is said and ends it', () async {
      final r = _Rig();
      final who = await asked(r);
      final out = (await r.runner.continueWho(
        who.id,
        const CallRequest(name: 'Zorblax'),
        messageId: 9,
      ))!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, "I couldn't find Zorblax in your contacts.");
    });

    test('digits are refused', () async {
      final r = _Rig();
      final who = await asked(r);
      final out = (await r.runner.continueWho(
        who.id,
        readCallPhrase('call 0412 345 678')!,
        messageId: 9,
      ))!;
      expect(out.line, 'I can only call people in your contacts.');
    });

    test('no name again asks again', () async {
      final r = _Rig();
      final who = await asked(r);
      final out = (await r.runner.continueWho(
        who.id,
        const CallRequest(),
        messageId: 9,
      ))!;
      expect(out.end, CallEnd.asks);
      expect(out.prompt, isA<CallWho>());
      expect(out.prompt!.id, isNot(who.id));
    });

    test('an old question cannot be answered', () async {
      final r = _Rig();
      final who = await asked(r);
      r.runner.cancel();
      expect(
        await r.runner.continueWho(
          who.id,
          const CallRequest(name: 'Mum'),
          messageId: 9,
        ),
        isNull,
      );
      expect(r.contacts.statusChecks, 0);
    });

    test('cancelling it says Okay', () async {
      final r = _Rig();
      await asked(r);
      expect(r.runner.cancel()!.line, 'Okay.');
    });
  });

  group('an answer that is not clear', () {
    test(
      'cancels the question with a plain line and touches nothing',
      () async {
        final r = _Rig()..playing = true;
        await r.say('call Mum');
        final out = r.runner.cancel(unclear: true)!;
        expect(out.end, CallEnd.stopped);
        expect(
          out.line,
          "I didn't catch that, so I've dropped the call. "
          'Say call and a name to try again.',
        );
        expect(r.runner.prompt, isNull);
        expect(r.log, isEmpty);
        expect(r.dialer.dialed, isEmpty);
      },
    );
  });

  group('the phone is slow to answer', () {
    test('a status that never comes is the same sentence', () async {
      final r = _Rig();
      r.contacts.statusGate = Completer<void>();
      final out = (await r.say('call Mum'))!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, "I couldn't read your contacts.");
      expect(r.dialer.dialed, isEmpty);
    });

    test(
      'a phone that never says it can call is a phone that cannot',
      () async {
        final r = _Rig();
        r.dialer.placeGate = Completer<void>();
        final out = (await r.say('call Mum'))!;
        expect(out.end, CallEnd.stopped);
        expect(out.line, "This phone can't place calls.");
        expect(r.contacts.statusChecks, 0);
      },
    );

    test('a home region that never comes is not needed', () async {
      final r = _Rig();
      r.dialer.regionGate = Completer<void>();
      final out = (await r.say('call Mum'))!;
      expect(out.end, CallEnd.asks);
      expect(out.prompt, isA<CallConfirm>());
    });

    test(
      'the permission prompt is not cut short: the person may take a while',
      () async {
        final r = _Rig(status: ContactsStatus.denied);
        final explain = (await r.say('call Mum'))!.prompt as CallExplain;
        final gate = Completer<void>();
        final slow = _SlowRequest(r.contacts, gate);
        final runner = CallRunner(
          contacts: slow,
          dialer: r.dialer,
          pauseMusic: () async => false,
          resumeMusic: () async {},
          promptRefused: () => false,
          markRefused: () {},
          readTimeout: const Duration(milliseconds: 80),
        );
        final first = (await runner.start(
          readCallPhrase('call Mum')!,
          messageId: 1,
        ))!;
        final pending = runner.continueCall(first.prompt!.id, messageId: 1);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        gate.complete();
        final out = (await pending)!;
        expect(out.prompt, isA<CallConfirm>());
        expect(explain.id, isNonZero);
      },
    );
  });

  group('what is printed', () {
    test('no prompt or outcome prints a name or a number', () async {
      final r = _Rig();
      final confirm = (await r.say('call Mum'))!;
      final several = (await r.say('call John'))!;
      final numbers = (await r.say('call Priya'))!;
      for (final out in [confirm, several, numbers]) {
        final text = '${out.prompt} $out';
        expect(text, isNot(contains('Mum')));
        expect(text, isNot(contains('John')));
        expect(text, isNot(contains('Priya')));
        expect(text, isNot(matches(RegExp(r'\d{4}'))));
      }
      final p = confirm.prompt as CallConfirm;
      for (final o in (several.prompt as CallChoose).options) {
        expect('$o', isNot(contains('John')));
        expect('$o', isNot(matches(RegExp(r'\d{4}'))));
      }
      expect('$p', isNot(contains('0400')));
    });
  });

  group('placing the call directly', () {
    final tripleZero = contactEntry('Ambulance', const [
      ContactNumber(number: '000', label: mobile),
    ]);
    final shortCode = contactEntry('Help Line', const [
      ContactNumber(number: '13 11 14', label: mobile),
    ]);
    final ibu = contactEntry('Ibu', const [
      ContactNumber(number: '0400 000 181', label: mobile),
    ]);
    final mama = contactEntry('Mama', const [
      ContactNumber(number: '0400 000 182', label: mobile),
    ]);
    final amma = contactEntry('Amma', const [
      ContactNumber(number: '0400 000 183', label: mobile),
    ]);

    _Rig directRig({
      bool allowed = true,
      bool playing = false,
      bool asked = true,
    }) {
      final r = _Rig(
        contacts: [...phoneBook, tripleZero, shortCode, ibu, mama, amma],
      );
      r.direct = true;
      r.dialer.callAllowed = allowed;
      r.playing = playing;
      r.phoneAsked = asked;
      return r;
    }

    group('a sure match rings at once', () {
      test('no question, no dialer: the phone is called', () async {
        final r = directRig(playing: true);
        final out = (await r.say('call Mum'))!;
        expect(out.end, CallEnd.opened);
        expect(out.how, CallHow.direct);
        expect(out.name, 'Mum');
        expect(out.line, 'Calling Mum.');
        expect(out.note, 'Calling Mum');
        expect(out.prompt, isNull);
        expect(r.runner.prompt, isNull);
        expect(r.dialer.called, ['0400000111']);
        expect(r.dialer.dialed, isEmpty);
        expect(r.log, ['pause', 'direct']);
        expect(r.playing, isFalse, reason: 'the music stays paused');
      });

      test('call Ibu rings Ibu and offers nobody else', () async {
        final r = directRig();
        final out = (await r.say('call Ibu'))!;
        expect(out.end, CallEnd.opened);
        expect(out.line, 'Calling Ibu.');
        expect(r.dialer.called, ['0400000181']);
        expect(r.runner.prompt, isNull);
      });

      test('the number given is digits and a plus only', () async {
        final r = directRig();
        await r.say('call Dad');
        expect(r.dialer.called, ['+61400000121']);
      });

      test('the number of the label that was asked for is called', () async {
        final r = directRig();
        final out = (await r.say('call Mum on work'))!;
        expect(out.how, CallHow.direct);
        expect(r.dialer.called, ['0255500113']);
      });

      test('the voice hand-off runs before the call is placed', () async {
        final r = directRig(playing: true);
        final request = readCallPhrase('call Mum')!;
        await r.runner.start(
          request,
          messageId: 7,
          beforeLaunch: () async => r.log.add('let go'),
        );
        expect(r.log, ['pause', 'let go', 'direct']);
      });

      test('the name said after "Who should I call?" rings at once', () async {
        final r = directRig();
        final ask = (await r.say('call'))!.prompt!;
        final out = (await r.runner.continueWho(
          ask.id,
          readCallPhrase('call Dad')!,
          messageId: 8,
        ))!;
        expect(out.how, CallHow.direct);
        expect(r.dialer.called, ['+61400000121']);
      });

      test('the Contacts explanation leads on to the call', () async {
        final r = _Rig(status: ContactsStatus.denied);
        r.direct = true;
        r.phoneAsked = true;
        r.dialer.callAllowed = true;
        final ask = (await r.say('call Mum'))!.prompt as CallExplain;
        final out = (await r.runner.continueCall(ask.id, messageId: 8))!;
        expect(out.how, CallHow.direct);
        expect(r.dialer.called, ['0400000111']);
      });
    });

    group('it still asks when it is not sure', () {
      test('with the switch off the Call question is asked', () async {
        final r = directRig(playing: true)..direct = false;
        final out = (await r.say('call Mum'))!;
        expect(out.end, CallEnd.asks);
        expect(out.line, 'Call Mum, mobile?');
        expect(r.dialer.called, isEmpty);
        expect(r.dialer.dialed, isEmpty);
        expect(r.log, isEmpty, reason: 'nothing is paused before the yes');
        final p = out.prompt as CallConfirm;
        final done = (await r.runner.confirm(p.id))!;
        expect(done.how, CallHow.dialer);
        expect(done.line, 'Opened the phone app for Mum.');
        expect(r.dialer.dialed, ['0400000111']);
        expect(r.dialer.called, isEmpty);
        expect(r.log, ['pause', 'dial']);
      });

      test('a guess is asked before it rings', () async {
        final r = directRig();
        final out = (await r.say('call Don'))!;
        expect(out.end, CallEnd.asks);
        expect(out.prompt, isA<CallConfirm>());
        expect(r.dialer.called, isEmpty);
      });

      test('another country is asked before it rings', () async {
        final r = directRig();
        final out = (await r.say('call Aunt Beatrix'))!;
        expect(out.end, CallEnd.asks);
        final p = out.prompt as CallConfirm;
        expect(p.international, isTrue);
        expect(r.dialer.called, isEmpty);
        final done = (await r.runner.confirm(p.id))!;
        expect(done.how, CallHow.direct);
        expect(r.dialer.called, ['+442079460001']);
      });

      test('several people are asked which, and a tap rings', () async {
        final r = directRig();
        final p = (await r.say('call John'))!.prompt as CallChoose;
        expect(r.dialer.called, isEmpty);
        final at = p.options.indexWhere((o) => o.name == 'John Baker');
        final out = (await r.runner.choose(p.id, at, messageId: 8))!;
        expect(out.how, CallHow.direct);
        expect(out.line, 'Calling John Baker.');
        expect(r.dialer.called, ['0400000132']);
        expect(r.dialer.dialed, isEmpty);
      });

      test('a person picked in words rings with no second question', () async {
        final r = directRig();
        final p = (await r.say('call John'))!.prompt as CallChoose;
        final at = p.options.indexWhere((o) => o.name == 'John Chen');
        final out = (await r.runner.choose(
          p.id,
          at,
          thenConfirm: true,
          messageId: 8,
        ))!;
        expect(out.end, CallEnd.opened);
        expect(out.how, CallHow.direct);
        expect(r.dialer.called, ['0400000133']);
      });

      test(
        'a person picked in words is asked when the switch is off',
        () async {
          final r = directRig()..direct = false;
          final p = (await r.say('call John'))!.prompt as CallChoose;
          final at = p.options.indexWhere((o) => o.name == 'John Chen');
          final ask = (await r.runner.choose(
            p.id,
            at,
            thenConfirm: true,
            messageId: 8,
          ))!;
          expect(ask.end, CallEnd.asks);
          expect(r.dialer.called, isEmpty);
          expect(r.dialer.dialed, isEmpty);
        },
      );

      test('which number is asked when a person has two', () async {
        final r = directRig();
        final out = (await r.say('call Priya'))!;
        expect(out.end, CallEnd.asks);
        expect(out.prompt, isA<CallChoose>());
        expect(r.dialer.called, isEmpty);
      });
    });

    group('the Phone permission', () {
      test('is asked once, with an explanation first', () async {
        final r = directRig(allowed: false, asked: false, playing: true);
        final out = (await r.say('call Ibu'))!;
        expect(out.end, CallEnd.asks);
        final p = out.prompt as CallPhoneExplain;
        expect(out.line, phoneExplainLine);
        expect(p.messageId, 7);
        expect(r.dialer.permissionRequests, 0, reason: 'explained first');
        expect(r.dialer.called, isEmpty);
        expect(r.dialer.dialed, isEmpty);
        expect(r.log, isEmpty, reason: 'nothing is paused while it waits');
        expect(r.phoneAsked, isTrue);
        expect(r.runner.prompt, same(p));
      });

      test('allowed on the prompt: the call is placed', () async {
        final r = directRig(allowed: false, asked: false, playing: true);
        r.dialer.permissionAnswer = true;
        final p = (await r.say('call Ibu'))!.prompt as CallPhoneExplain;
        final out = (await r.runner.continuePhone(p.id))!;
        expect(r.dialer.permissionRequests, 1);
        expect(out.end, CallEnd.opened);
        expect(out.how, CallHow.direct);
        expect(out.line, 'Calling Ibu.');
        expect(r.dialer.called, ['0400000181']);
        expect(r.dialer.dialed, isEmpty);
        expect(r.log, ['pause', 'direct']);
      });

      test(
        'the voice hand-off runs after the prompt, before the call',
        () async {
          final r = directRig(allowed: false, asked: false);
          final p = (await r.say('call Ibu'))!.prompt as CallPhoneExplain;
          await r.runner.continuePhone(
            p.id,
            beforeLaunch: () async => r.log.add('let go'),
          );
          expect(r.log, ['let go', 'direct']);
        },
      );

      test('refused on the prompt: the dialer opens, and it says so', () async {
        final r = directRig(allowed: false, asked: false, playing: true);
        r.dialer.permissionAnswer = false;
        final p = (await r.say('call Ibu'))!.prompt as CallPhoneExplain;
        final out = (await r.runner.continuePhone(p.id))!;
        expect(out.end, CallEnd.opened);
        expect(out.how, CallHow.fellBack);
        expect(
          out.line,
          "I couldn't place the call directly, so I opened the phone app for Ibu.",
        );
        expect(r.dialer.called, isEmpty);
        expect(r.dialer.dialed, ['0400000181']);
        expect(r.log, ['pause', 'dial']);
      });

      test('is not asked a second time: the dialer opens at once', () async {
        final r = directRig(allowed: false, asked: true);
        final out = (await r.say('call Ibu'))!;
        expect(out.end, CallEnd.opened);
        expect(out.how, CallHow.fellBack);
        expect(r.dialer.permissionRequests, 0);
        expect(r.dialer.dialed, ['0400000181']);
        expect(r.dialer.called, isEmpty);
      });

      test('is not asked when the switch is off', () async {
        final r = directRig(allowed: false, asked: false)..direct = false;
        final out = (await r.say('call Ibu'))!;
        expect(out.prompt, isA<CallConfirm>());
        final done = (await r.runner.confirm(out.prompt!.id))!;
        expect(done.how, CallHow.dialer);
        expect(r.dialer.permissionRequests, 0);
        expect(r.phoneAsked, isFalse);
      });

      test('is not asked for an emergency number', () async {
        final r = directRig(allowed: false, asked: false);
        final out = (await r.say('call Ambulance'))!;
        expect(out.how, CallHow.dialer);
        expect(out.prompt, isNull);
        expect(r.dialer.permissionRequests, 0);
        expect(r.dialer.dialed, ['000']);
        expect(r.phoneAsked, isFalse);
      });

      test(
        'a no to the explanation drops the call and dials nothing',
        () async {
          final r = directRig(allowed: false, asked: false, playing: true);
          final p = (await r.say('call Ibu'))!.prompt as CallPhoneExplain;
          final out = r.runner.cancel()!;
          expect(out.end, CallEnd.stopped);
          expect(r.dialer.permissionRequests, 0);
          expect(r.dialer.called, isEmpty);
          expect(r.dialer.dialed, isEmpty);
          expect(await r.runner.continuePhone(p.id), isNull);
        },
      );

      test('an old question cannot be answered twice', () async {
        final r = directRig(allowed: false, asked: false);
        final p = (await r.say('call Ibu'))!.prompt as CallPhoneExplain;
        final both = await Future.wait([
          r.runner.continuePhone(p.id),
          r.runner.continuePhone(p.id),
        ]);
        expect(both.where((o) => o != null), hasLength(1));
        expect(r.dialer.permissionRequests, 1);
      });
    });

    test(
      'a permission taken back falls back to the dialer, and says so',
      () async {
        final r = directRig(allowed: false, playing: true);
        final out = (await r.say('call Mum'))!;
        expect(out.end, CallEnd.opened);
        expect(out.how, CallHow.fellBack);
        expect(
          out.note,
          "Couldn't place the call directly, opened the phone app for Mum",
        );
        expect(r.dialer.called, isEmpty);
        expect(r.dialer.dialed, ['0400000111']);
        expect(r.log, ['pause', 'dial']);
        expect(
          r.playing,
          isFalse,
          reason: 'the dialer is open, music stays off',
        );
      },
    );

    test('a call that fails falls back to the dialer, and says so', () async {
      final r = directRig(playing: true);
      r.dialer.callError = const DialerUnavailable();
      final out = (await r.say('call Mum'))!;
      expect(out.how, CallHow.fellBack);
      expect(out.line, contains('opened the phone app for Mum'));
      expect(r.dialer.dialed, ['0400000111']);
      expect(r.log, ['pause', 'direct', 'dial']);
    });

    test(
      'any error from the native side falls back, without its text',
      () async {
        final r = directRig();
        r.dialer.callError = StateError('Mum +61400000111');
        final out = (await r.say('call Mum'))!;
        expect(out.how, CallHow.fellBack);
        expect(out.line, isNot(contains('StateError')));
        expect(out.line, isNot(contains('400')));
        expect(r.dialer.dialed, ['0400000111']);
      },
    );

    test('if the dialer fails as well the music starts again', () async {
      final r = directRig(playing: true);
      r.dialer.callError = const DialerUnavailable();
      r.dialer.dialError = const DialerUnavailable();
      final out = (await r.say('call Mum'))!;
      expect(out.end, CallEnd.stopped);
      expect(out.line, "I couldn't open the phone app.");
      expect(r.log, ['pause', 'direct', 'dial', 'resume']);
      expect(r.playing, isTrue);
    });

    test('a stop while the permission is checked places no call', () async {
      final r = directRig(playing: true);
      r.dialer.directGate = Completer<void>();
      // A sure match is called at once, so the call itself waits on the gate.
      final pending = r.say('call Mum');
      await pumpEventQueue();
      r.runner.reset();
      r.dialer.directGate!.complete();
      expect(await pending, isNull);
      expect(r.dialer.called, isEmpty);
      expect(r.dialer.dialed, isEmpty);
      expect(r.log, isEmpty, reason: 'nothing was paused while it waited');
      expect(r.playing, isTrue);
    });

    test('an emergency number always goes to the dialer', () async {
      final r = directRig(playing: true);
      final out = (await r.say('call Ambulance'))!;
      expect(out.how, CallHow.dialer);
      expect(out.line, 'Opened the phone app for Ambulance.');
      expect(r.dialer.dialed, ['000']);
      expect(r.dialer.called, isEmpty);
      expect(r.log, ['pause', 'dial'], reason: 'never even tried directly');
    });

    test('a short service number goes to the dialer too', () async {
      final r = directRig();
      final out = (await r.say('call Help Line'))!;
      expect(out.how, CallHow.dialer);
      expect(r.dialer.dialed, ['131114']);
      expect(r.dialer.called, isEmpty);
    });

    test('a call abandoned before it is placed goes nowhere', () async {
      final r = directRig(playing: true);
      final gate = Completer<void>();
      final first = r.runner.start(
        readCallPhrase('call Mum')!,
        messageId: 7,
        beforeLaunch: () => gate.future,
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      r.runner.reset();
      gate.complete();
      expect(await first, isNull);
      expect(r.dialer.called, isEmpty);
      expect(r.dialer.dialed, isEmpty);
      expect(r.playing, isTrue, reason: 'the music was given back');
    });

    test('a double confirm places one call', () async {
      final r = directRig();
      final p = (await r.say('call Aunt Beatrix'))!.prompt as CallConfirm;
      final both = await Future.wait([
        r.runner.confirm(p.id),
        r.runner.confirm(p.id),
      ]);
      expect(both.where((o) => o != null), hasLength(1));
      expect(r.dialer.called, hasLength(1));
      expect(await r.runner.confirm(p.id), isNull);
      expect(r.dialer.called, hasLength(1));
    });
  });
}

class _BrokenStatus extends FakeContacts {
  _BrokenStatus() : super(ContactsStatus.granted);

  @override
  Future<ContactsStatus> status() async => throw StateError('no');
}

class _SlowRequest extends FakeContacts {
  _SlowRequest(FakeContacts base, this.gate)
    : super(ContactsStatus.denied, list: base.list);

  final Completer<void> gate;

  @override
  Future<ContactsStatus> request() async {
    await gate.future;
    return super.request();
  }
}
