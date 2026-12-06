import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/views/assistant/voice_words.dart';

import '../support/fakes.dart' show trackModel;

const _listening = OrbState(OrbPhase.listening);
const _thinking = OrbState(OrbPhase.thinking);
const _speaking = OrbState(OrbPhase.speaking);

OrbState _paused(PauseReason reason) =>
    OrbState(OrbPhase.paused, reason: reason);

VoiceWords _words(VoiceState v, {bool captions = true, bool speak = true}) =>
    voiceWords(v, captions: captions, speak: speak);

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

    test('with the music paused the hint says so', () {
      final w = _words(
        const VoiceState(orb: _listening, opening: false, musicPaused: true),
      );
      expect(w.hint, 'Music is paused while we talk.');
    });

    test('with nothing playing the hint says how to leave', () {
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

    test(
      'with replies not spoken the answer stays until the person speaks',
      () {
        const done = VoiceState(
          orb: _listening,
          opening: false,
          reply: 'Here are four songs.',
        );
        expect(
          _text(_words(done, speak: false).reply!),
          'Here are four songs.',
        );
        expect(_words(done).reply, isNull, reason: 'it was said, not shown');
      },
    );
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

    test('with replies not spoken the reply shows as it is written', () {
      final w = _words(
        const VoiceState(orb: _thinking, opening: false, reply: 'Here are'),
        speak: false,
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
    test('after silence it says it is paused and how to wake it', () {
      final w = _words(
        VoiceState(orb: _paused(PauseReason.silence), opening: false),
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

    test('waiting to close after music is drawn as speaking, with the line '
        'that says Undo is in the chat', () {
      final w = _words(
        VoiceState(
          orb: _paused(PauseReason.silence),
          opening: false,
          willClose: true,
          reply: 'Playing Munbe Vaa.',
          upFirst: trackModel(7, title: 'Munbe Vaa'),
        ),
      );
      expect(w.phase, OrbPhase.speaking);
      expect(w.reply, [
        const VoiceSpan('Playing '),
        const VoiceSpan('Munbe Vaa', bold: true),
        const VoiceSpan('.'),
      ]);
      expect(w.sub, contains('Undo is in the chat'));
      expect(w.hint, 'Swipe down to go back to the chat.');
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
