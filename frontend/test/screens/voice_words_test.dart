import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/calls/call_voice.dart';
import 'package:tempo/src/views/assistant/voice_words.dart';

import '../support/fakes.dart' show trackModel;

const _listening = OrbState(OrbPhase.listening);
const _thinking = OrbState(OrbPhase.thinking);
const _speaking = OrbState(OrbPhase.speaking);

OrbState _paused(PauseReason reason) =>
    OrbState(OrbPhase.paused, reason: reason);

VoiceWords _words(VoiceState v, {bool captions = true}) =>
    voiceWords(v, captions: captions);

String _text(List<VoiceSpan> spans) => spans.map((s) => s.text).join();

void main() {
  group('listening', () {
    test('just opened it says to go ahead, with something to try', () {
      final w = _words(const VoiceState(orb: _listening, opening: false));
      expect(w.phase, OrbPhase.listening);
      expect(w.headline, "Go ahead, I'm listening");
      expect(w.sub, voiceTry);
      expect(w.hearing, isFalse);
      expect(w.transcript, isNull);
    });

    test('the very first frames, before the microphone is checked, are '
        'drawn as listening', () {
      final w = _words(const VoiceState());
      expect(w.phase, OrbPhase.listening);
      expect(w.headline, "Go ahead, I'm listening");
    });

    test('the hint says how to leave', () {
      final w = _words(const VoiceState(orb: _listening, opening: false));
      expect(w.hint, 'Swipe down to go back to the chat.');
    });

    test('hearing you shows the words so far, the last one grey', () {
      final w = _words(
        const VoiceState(
          orb: _listening,
          opening: false,
          heard: 'play something upbeat from the ni',
        ),
      );
      expect(w.hearing, isTrue);
      expect(w.headline, isNull);
      expect(w.transcript!.done, 'play something upbeat from the ');
      expect(w.transcript!.tail, 'ni');
      expect(w.sub, isNull);
    });

    test('one word has nothing before it', () {
      final w = _words(
        const VoiceState(orb: _listening, opening: false, heard: 'play'),
      );
      expect(w.transcript, (done: '', tail: 'play'));
    });

    test('a loud voice is hearing you even before words come', () {
      final w = _words(
        const VoiceState(orb: _listening, opening: false, level: 0.8),
      );
      expect(w.hearing, isTrue);
      expect(w.headline, "Go ahead, I'm listening");
    });

    test('with captions off the words stay out, the orb still hears', () {
      final w = _words(
        const VoiceState(orb: _listening, opening: false, heard: 'play'),
        captions: false,
      );
      expect(w.transcript, isNull);
      expect(w.headline, "Go ahead, I'm listening");
    });

    test('the answer stays until the person speaks', () {
      const done = VoiceState(
        orb: _listening,
        opening: false,
        reply: 'Here are four songs.',
      );
      expect(_text(_words(done).reply!), 'Here are four songs.');
    });

    test('with the answer on screen the hint says it is listening again', () {
      // The answer takes the place of the "Go ahead" line, so the hint is
      // what tells the person that they can talk now.
      const done = VoiceState(
        orb: _listening,
        opening: false,
        reply: 'Playing Munbe Vaa',
      );
      expect(_words(done).hint, 'Listening. Say what you want next.');
      expect(_words(done, captions: false).hint, isNot(_words(done).hint));
    });

    test('with captions off the answer stays out too', () {
      const done = VoiceState(
        orb: _listening,
        opening: false,
        reply: 'Here are four songs.',
      );
      expect(_words(done, captions: false).reply, isNull);
    });

    test('a short answer such as Playing and a title stays under the orb', () {
      const done = VoiceState(
        orb: _listening,
        opening: false,
        reply: 'Playing Munbe Vaa',
        heard: '',
      );
      expect(_text(_words(done).reply!), 'Playing Munbe Vaa');
      expect(_words(done).headline, isNull);
    });
  });

  group('thinking', () {
    test('names what the assistant is doing, and says the step', () {
      final w = _words(
        const VoiceState(
          orb: _thinking,
          opening: false,
          tool: 'search_library',
          step: 'Searching your library',
        ),
      );
      expect(w.phase, OrbPhase.thinking);
      expect(w.headline, 'Looking in your library');
      expect(w.sub, 'Searching your library');
      expect(w.dots, isTrue);
      expect(w.hint, 'Tap the orb to cancel.');
    });

    test('says only that it thinks before it has a step', () {
      final w = _words(
        const VoiceState(orb: _thinking, opening: false, step: 'Thinking'),
      );
      expect(w.headline, 'Thinking');
      expect(w.sub, isNull);
    });

    test('has a line for each tool', () {
      expect(thinkingHeadline('get_album'), 'Looking in your library');
      expect(thinkingHeadline('list_facets'), 'Looking in your library');
      expect(thinkingHeadline('get_listening_history'), isNotEmpty);
      expect(thinkingHeadline('play'), 'Getting the music ready');
      expect(thinkingHeadline('propose_playlist'), isNotEmpty);
      expect(thinkingHeadline('something new'), 'Thinking');
    });

    test('the reply shows as it is written', () {
      final w = _words(
        const VoiceState(orb: _thinking, opening: false, reply: 'Here are'),
      );
      expect(_text(w.reply!), 'Here are');
      expect(w.headline, isNull);
    });
  });

  group('speaking', () {
    final song = trackModel(5, title: 'Neon Highways');

    test('shows what has been said so far, the song in bold, and Up first', () {
      final w = _words(
        VoiceState(
          orb: _speaking,
          opening: false,
          reply:
              'Found 12 tracks. Starting with Neon Highways by Velvet Static.',
          spoken: 'Found 12 tracks.',
          upFirst: song,
        ),
      );
      expect(w.phase, OrbPhase.speaking);
      expect(_text(w.reply!), 'Found 12 tracks.');
      expect(w.upFirst, song);
      expect(w.hint, 'Tap the orb to talk over me.');
    });

    test('puts the song in bold when its name is in the line', () {
      final w = _words(
        VoiceState(
          orb: _speaking,
          opening: false,
          spoken: 'Starting with Neon Highways by Velvet Static.',
          upFirst: song,
        ),
      );
      expect(w.reply, [
        const VoiceSpan('Starting with '),
        const VoiceSpan('Neon Highways', bold: true),
        const VoiceSpan(' by Velvet Static.'),
      ]);
    });

    test('a mark the model wrote is bold too', () {
      final w = _words(
        const VoiceState(
          orb: _speaking,
          opening: false,
          spoken: 'Playing **Munbe Vaa** now.',
        ),
      );
      expect(w.reply, [
        const VoiceSpan('Playing '),
        const VoiceSpan('Munbe Vaa', bold: true),
        const VoiceSpan(' now.'),
      ]);
    });

    test('with captions off no words show, the Up first row still does', () {
      final w = _words(
        VoiceState(
          orb: _speaking,
          opening: false,
          spoken: 'Found 12 tracks.',
          upFirst: song,
        ),
        captions: false,
      );
      expect(w.reply, isNull);
      expect(w.upFirst, song);
    });
  });

  group('paused', () {
    test('with no reason it says it is paused and how to wake it', () {
      final w = _words(
        VoiceState(orb: _paused(PauseReason.none), opening: false),
      );
      expect(w.phase, OrbPhase.paused);
      expect(w.dim, isFalse);
      expect(w.headline, 'Paused');
      expect(w.sub, 'Tap the orb when you want to talk.');
      expect(w.hint, 'Swipe down to go back to the chat.');
    });

    test('another app has the audio', () {
      final w = _words(
        VoiceState(orb: _paused(PauseReason.audioTaken), opening: false),
      );
      expect(w.headline, 'Paused');
      expect(w.sub, 'Another app is using the audio.');
      expect(w.hint, 'Tap the orb to start again.');
    });

    test('a sentence to confirm is asked back, to be said yes to', () {
      final w = _words(
        VoiceState(
          orb: _paused(PauseReason.confirm),
          opening: false,
          pending: 'play moon gil tottam',
        ),
      );
      expect(w.phase, OrbPhase.paused);
      expect(w.headline, 'play moon gil tottam');
      expect(w.sub, contains('Say yes'));
      expect(w.hint, 'Swipe down to go back to the chat.');
    });
  });

  group('a question about a call', () {
    VoiceCall mum() => const VoiceCall(
      ask: VoiceCallAsk.confirm,
      words: CallWords(
        say: 'Call Mum, mobile?',
        headline: 'Call Mum, mobile?',
        detail: '0400 000 111\nSay yes to call, or no.',
      ),
    );

    test('the question is the main line and the number is under it', () {
      final w = _words(
        VoiceState(orb: _paused(PauseReason.call), opening: false, call: mum()),
      );
      expect(w.phase, OrbPhase.paused);
      expect(w.dim, isFalse);
      expect(w.headline, 'Call Mum, mobile?');
      expect(w.sub, contains('0400 000 111'));
      expect(w.sub, contains('Say yes'));
      expect(w.openSettings, isFalse);
    });

    test('a tap on the orb cancels it, and the hint says so', () {
      final w = _words(
        VoiceState(orb: _paused(PauseReason.call), opening: false, call: mum()),
      );
      expect(w.hint, 'Tap the orb to cancel.');
    });

    test('it is a question that matters, so captions off do not hide it', () {
      final w = _words(
        VoiceState(orb: _paused(PauseReason.call), opening: false, call: mum()),
        captions: false,
      );
      expect(w.headline, 'Call Mum, mobile?');
      expect(w.sub, isNotNull);
    });

    test('a question with no more to show still has a hint', () {
      final w = _words(
        VoiceState(orb: _paused(PauseReason.call), opening: false),
      );
      expect(w.hint, isNotEmpty);
      expect(w.headline, isNotNull);
    });

    test('who to call is asked on the same look', () {
      final w = _words(
        VoiceState(
          orb: _paused(PauseReason.call),
          opening: false,
          call: const VoiceCall(
            ask: VoiceCallAsk.who,
            words: CallWords(
              say: 'Who should I call?',
              headline: 'Who should I call?',
              detail: 'Say a name from your contacts, or no.',
            ),
          ),
        ),
      );
      expect(w.headline, 'Who should I call?');
      expect(w.sub, 'Say a name from your contacts, or no.');
    });

    test('Contacts off is said while the orb listens, with the button', () {
      final off = VoiceState(
        orb: _listening,
        opening: false,
        call: const VoiceCall(
          ask: VoiceCallAsk.off,
          words: CallWords(
            say: 'Contacts is off. Turn it on in Settings to call people.',
            headline: 'Contacts is off. Turn it on in Settings to call people.',
          ),
        ),
      );
      for (final captions in [true, false]) {
        final w = _words(off, captions: captions);
        expect(w.phase, OrbPhase.listening, reason: 'captions $captions');
        expect(w.headline, startsWith('Contacts is off'));
        expect(w.openSettings, isTrue);
      }
    });

    test('a listening orb with no call shows no button', () {
      final w = _words(const VoiceState(orb: _listening, opening: false));
      expect(w.openSettings, isFalse);
    });
  });

  group('the edge cases', () {
    test('a microphone that is off is dim, with the only button', () {
      final w = _words(
        VoiceState(
          orb: _paused(PauseReason.micOff),
          opening: false,
          canOpenSettings: true,
        ),
      );
      expect(w.dim, isTrue);
      expect(w.headline, 'Microphone is off');
      expect(w.sub, 'Allow it in Android settings to talk to Tempo.');
      expect(w.openSettings, isTrue);
      expect(w.hint, 'Or swipe down to go back to the chat.');
    });

    test('a phone with no speech recognition says so and has no button', () {
      final w = _words(
        VoiceState(
          orb: _paused(PauseReason.micOff),
          opening: false,
          noRecognizer: true,
        ),
      );
      expect(w.dim, isTrue);
      expect(w.headline, 'Speech recognition is off');
      expect(w.openSettings, isFalse);
    });

    test('a turn that failed is dim, and says the music is fine', () {
      final w = _words(
        VoiceState(
          orb: _paused(PauseReason.error),
          opening: false,
          failure: const ChatError(
            kind: ChatErrorKind.unavailable,
            message: 'Something broke.',
            code: 'internal_error',
          ),
        ),
      );
      expect(w.dim, isTrue);
      expect(w.headline, "Couldn't reach the model");
      expect(w.sub, 'Your music is fine. Tap the orb to try again.');
      expect(w.hint, 'Or swipe down to go back to the chat.');
    });

    test('a used up limit is said as it is, with nothing to retry', () {
      final w = _words(
        VoiceState(
          orb: _paused(PauseReason.error),
          opening: false,
          failure: const ChatError(
            kind: ChatErrorKind.limit,
            message: "You've used today's limit.",
            code: 'quota_exhausted',
          ),
        ),
      );
      expect(w.headline, "You've used today's limit.");
      expect(w.sub, isNull);
    });

    test(
      'the state lines stay with captions off, so the page is not blank',
      () {
        final w = _words(
          VoiceState(
            orb: _paused(PauseReason.micOff),
            opening: false,
            canOpenSettings: true,
          ),
          captions: false,
        );
        expect(w.headline, 'Microphone is off');
        expect(w.openSettings, isTrue);
      },
    );
  });

  group('waiting for the wake word', () {
    const waiting = OrbState(OrbPhase.paused, reason: PauseReason.waiting);

    test('it is a calm idle orb that says to say hey Tempo', () {
      final w = _words(const VoiceState(orb: waiting, opening: false));
      expect(w.phase, OrbPhase.paused);
      expect(w.dim, isFalse, reason: 'dim is the microphone-off look');
      expect(w.headline, 'Say "Hey Tempo"');
      expect(w.sub, 'Or tap the orb.');
      expect(w.hint, contains('Hey Tempo'));
    });

    test('the answer to the last command stays under the orb', () {
      final w = _words(
        VoiceState(
          orb: waiting,
          opening: false,
          reply: 'Playing Munbe Vaa',
          upFirst: trackModel(7, title: 'Munbe Vaa'),
        ),
      );
      expect(_text(w.reply!), 'Playing Munbe Vaa');
      expect(w.upFirst, isNotNull);
      expect(w.headline, isNull);
      expect(w.hint, contains('Hey Tempo'));
    });

    test('with captions off the answer stays out, the state line stays', () {
      final w = _words(
        const VoiceState(orb: waiting, opening: false, reply: 'Playing it'),
        captions: false,
      );
      expect(w.reply, isNull);
      expect(w.headline, 'Say "Hey Tempo"');
    });

    test('a detector that failed says to tap, with the reason once', () {
      final first = _words(
        const VoiceState(
          orb: waiting,
          opening: false,
          wakeFailed: true,
          wakeNotice: true,
        ),
      );
      expect(first.headline, 'Tap the orb to talk');
      expect(first.sub, contains('Hey Tempo'));
      expect(first.dim, isFalse);
      final later = _words(
        const VoiceState(orb: waiting, opening: false, wakeFailed: true),
      );
      expect(later.headline, 'Tap the orb to talk');
      expect(later.sub, isNull);
      expect(later.hint, isNot(contains('Say "Hey Tempo"')));
    });

    test('an opening page still draws as listening, as before', () {
      final w = _words(const VoiceState());
      expect(w.phase, OrbPhase.listening);
    });
  });

  test('every state has a hint', () {
    final states = <VoiceState>[
      const VoiceState(),
      const VoiceState(orb: _listening, opening: false),
      const VoiceState(orb: _thinking, opening: false),
      const VoiceState(orb: _speaking, opening: false),
      for (final r in PauseReason.values)
        VoiceState(orb: _paused(r), opening: false),
    ];
    for (final s in states) {
      expect(_words(s).hint, isNotEmpty, reason: '${s.orb}');
    }
  });
}
