import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:tempo/src/assistant/call_providers.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/device_voice.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';
import 'package:tempo/src/calls/call_prompt.dart';
import 'package:tempo/src/calls/contacts_port.dart';

import '../calls/fake_calls.dart';
import 'fake_playback.dart';
import 'fake_voice.dart';
import 'phone_recognizer.dart';
import 'support.dart';

// "call mum" said in voice mode, as the phone's recognizer really delivers it:
// through SpeechToTextInput and the plugin's channel, not as one finished
// sentence. A recognizer sends partial results while the person talks and may
// change its mind about the first word ("cool", then "call mum"), and the
// transcript keeps both pieces. Whatever the words come to, a sentence that
// is a call is answered on the phone and never sent to the server or the
// model, so the Contacts question or "I couldn't find ..." must follow, and
// the backend must hear nothing. Every name and number is made up.

const _timings = VoiceTimings(
  confirmWait: Duration(milliseconds: 80),
  quickEnd: Duration(milliseconds: 200),
  retry: Duration(milliseconds: 20),
  retryCap: Duration(milliseconds: 80),
  duckRelease: Duration(milliseconds: 60),
  recognizerGrab: Duration.zero,
  // These follow the recognizer's own end of turn; the pause tolerance has its
  // tests in speech_input_test.dart and voice_phone_recognizer_test.dart.
  pauseTolerance: Duration.zero,
);

/// How the contacts stand when the person speaks.
enum _Book {
  /// Contacts has not been allowed or refused yet: Android has not asked.
  notAsked,

  /// Allowed, with a contact called Mum.
  hasMum,

  /// Allowed, and nobody is called Mum.
  noMatch,

  /// Refused for good.
  refused,
}

class _Rig {
  _Rig(_Book book) {
    phone = PhoneRecognizer(
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger,
    )..install();
    contacts = FakeContacts(switch (book) {
      _Book.notAsked => ContactsStatus.denied,
      _Book.hasMum || _Book.noMatch => ContactsStatus.granted,
      _Book.refused => ContactsStatus.permanentlyDenied,
    }, list: book == _Book.noMatch ? [phoneBook[1]] : phoneBook);
    client.autoFinish = true;
    container = ProviderContainer(
      overrides: [
        assistantBackendProvider.overrideWithValue(backend),
        playbackPortProvider.overrideWithValue(FakePlayback()),
        assistantScopeProvider.overrideWithValue('test|ana'),
        // These tests are about the question that is asked first.
        assistantStorageProvider.overrideWithValue(
          MemoryAssistantStorage()
            ..writeSettings(const AssistantSettings(placeCallsDirectly: false)),
        ),
        deviceOfflineProvider.overrideWith((ref) => Stream.value(false)),
        // The real input over the plugin, not the fake that hands over one
        // finished sentence.
        speechInputProvider.overrideWithValue(
          SpeechToTextInput(SpeechToText.withMethodChannel()),
        ),
        speechClientProvider.overrideWithValue(client),
        micPermissionProvider.overrideWithValue(FakeMic(MicStatus.granted)),
        voiceAudioProvider.overrideWithValue(FakeVoiceAudio()),
        voiceTimingsProvider.overrideWithValue(_timings),
        contactsPortProvider.overrideWithValue(contacts),
        dialerPortProvider.overrideWithValue(dialer),
      ],
    );
    container.listen(chatControllerProvider, (_, _) {});
    container.listen(voiceControllerProvider, (_, _) {});
  }

  final backend = FakeAssistantBackend();
  final client = FakeSpeechClient();
  final dialer = FakeDialer();
  late final PhoneRecognizer phone;
  late final FakeContacts contacts;
  late final ProviderContainer container;

  ChatState get chat => container.read(chatControllerProvider);
  CallPrompt? get prompt => chat.callPrompt;

  Future<void> settle() async {
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> open() async {
    await container.read(voiceControllerProvider.notifier).start();
    await settle();
  }

  /// The person says a sentence: the recognizer sends each of [partials] as
  /// the words so far, then the final result.
  Future<void> say(
    List<String> partials,
    String last, {
    double confidence = 0.9,
  }) async {
    for (final words in partials) {
      phone.partial(words, confidence: confidence);
      await settle();
    }
    phone.finalWords(last, confidence: confidence);
    await settle();
  }

  /// The server was not asked a thing, and the model was not either.
  void expectSilent() {
    expect(backend.resolved, isEmpty);
    expect(backend.requests, isEmpty);
    expect(backend.calls, isEmpty);
  }

  void dispose() {
    container.dispose();
    phone.uninstall();
  }
}

/// What the phone does with "call Mum" in each state of the contacts.
void _expectAnsweredOnThePhone(_Rig r, _Book book) {
  r.expectSilent();
  expect(r.dialer.dialed, isEmpty, reason: 'nothing dials before a yes');
  switch (book) {
    case _Book.notAsked:
      expect(r.prompt, isA<CallExplain>(), reason: 'the reason, then Android');
    case _Book.hasMum:
      expect(r.prompt, isA<CallConfirm>());
    case _Book.noMatch:
      expect(r.prompt, isNull);
      expect(r.chat.messages.last.text, startsWith("I couldn't find"));
    case _Book.refused:
      expect(r.prompt, isA<CallContactsOff>());
  }
}

/// What the recognizer can deliver for "call mum". [partials] come first.
typedef _Said = ({List<String> partials, String last});

_Said _once(String words) => (partials: const [], last: words);

_Said _grows(String words) {
  final parts = words.split(' ');
  return (
    partials: [for (var i = 1; i < parts.length; i++) parts.take(i).join(' ')],
    last: words,
  );
}

/// The recognizer first hears [first], then changes its mind to [words]. The
/// transcript keeps both ("cool call mum").
_Said _revised(String first, String words) =>
    (partials: [first, words], last: words);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('call mum, said once and heard whole', () {
    final heard = {
      'call mum': _once('call mum'),
      'call mum, said word by word': _grows('call mum'),
      'Call Mum': _once('Call Mum'),
      'call mom': _once('call mom'),
      'call mum.': _once('call mum.'),
      'call mum please': _once('call mum please'),
      'call my mum': _once('call my mum'),
    };
    for (final book in _Book.values) {
      for (final h in heard.entries) {
        test('${book.name}: ${h.key}', () async {
          final r = _Rig(book);
          addTearDown(r.dispose);
          await r.open();
          await r.say(h.value.partials, h.value.last);
          _expectAnsweredOnThePhone(r, book);
        });
      }
    }
  });

  group('call mum, after the recognizer changed its first word', () {
    // Each of these is a result an Android recognizer is known to be able to
    // send for a short command: a word that sounds like the first one, then
    // the real sentence.
    final heard = {
      'cool, then call mum': _revised('cool', 'call mum'),
      'hall, then call mum': _revised('hall', 'call mum'),
      'all, then call my mum': _revised('all', 'call my mum'),
      'called, then call mum please': _revised('called', 'call mum please'),
      'Paul, then Call Mom.': _revised('Paul', 'Call Mom.'),
    };
    for (final book in _Book.values) {
      for (final h in heard.entries) {
        test('${book.name}: ${h.key}', () async {
          final r = _Rig(book);
          addTearDown(r.dispose);
          await r.open();
          await r.say(h.value.partials, h.value.last);
          _expectAnsweredOnThePhone(r, book);
        });
      }
    }

    for (final confidence in [0.0, 0.4]) {
      test('with the phone giving a confidence of $confidence', () async {
        final r = _Rig(_Book.hasMum);
        addTearDown(r.dispose);
        await r.open();
        final said = _revised('cool', 'call mum');
        await r.say(said.partials, said.last, confidence: confidence);
        _expectAnsweredOnThePhone(r, _Book.hasMum);
      });
    }

    test('the chat shows the call sentence, without the stray word', () async {
      final r = _Rig(_Book.hasMum);
      addTearDown(r.dispose);
      await r.open();
      final said = _revised('cool', 'call mum');
      await r.say(said.partials, said.last);
      expect(r.chat.messages.first.text, 'call mum');
      expect(r.chat.messages.first.voice, isTrue);
    });

    test("a yes opens the phone app with Mum's number", () async {
      final r = _Rig(_Book.hasMum);
      addTearDown(r.dispose);
      await r.open();
      final said = _revised('cool', 'call mum');
      await r.say(said.partials, said.last);
      await r.say(const [], 'yes');
      expect(r.dialer.dialed, ['0400000111']);
      r.expectSilent();
    });
  });

  // The fix looks for a call only where the recognizer started a new piece,
  // so it must not turn other sentences into calls.
  group('what is not a call still goes on as before', () {
    test('play call me maybe, after a revised first word, reaches the '
        'command reader and is not taken for a call', () async {
      final r = _Rig(_Book.hasMum);
      addTearDown(r.dispose);
      await r.open();
      final said = _revised('plea', 'play call me maybe');
      await r.say(said.partials, said.last);
      expect(r.backend.resolved, hasLength(1));
      expect(r.backend.resolved.single, contains('call me maybe'));
      expect(r.prompt, isNull);
      expect(r.contacts.reads, 0);
      expect(r.contacts.statusChecks, 0);
      expect(r.dialer.dialed, isEmpty);
    });

    test(
      'a song whose first word was revised is sent whole, as it was',
      () async {
        final r = _Rig(_Book.hasMum);
        addTearDown(r.dispose);
        await r.open();
        final said = _revised('plea moon', 'play moon bay');
        await r.say(said.partials, said.last);
        expect(r.backend.resolved, ['plea moon play moon bay']);
        expect(r.contacts.statusChecks, 0);
      },
    );

    test('a plain sentence is sent as it was', () async {
      final r = _Rig(_Book.hasMum);
      addTearDown(r.dispose);
      await r.open();
      await r.say(const [], 'play something nice');
      expect(r.backend.resolved, ['play something nice']);
      expect(r.contacts.statusChecks, 0);
    });
  });
}
