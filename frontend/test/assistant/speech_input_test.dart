import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:tempo/src/assistant/device_voice.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

import 'phone_recognizer.dart';

// SpeechToTextInput, driven the way the phone drives it: the real
// speech_to_text plugin (Dart side, unchanged) over its real platform channel,
// with the Android half played by PhoneRecognizer (phone_recognizer.dart),
// which follows SpeechToTextPlugin.kt: results are forwarded as they come (partial 0, intermediate 1, final 2),
// onEndOfSpeech starts a pauseFor timer that reports notListening and done,
// an error reports notListening and done first and the error after, and
// stop or cancel report notListening and done. What it cannot say is what the
// phone's real recognizer sends after a pause; the scenarios use the shapes
// that recognizers are known to be able to send, and the results below hold
// for those shapes.

class _Rig {
  _Rig(this.async) {
    phone = PhoneRecognizer(
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger,
    )..install();
    input = SpeechToTextInput(
      SpeechToText.withMethodChannel(),
      null,
      const Duration(milliseconds: 600),
    );
  }

  final FakeAsync async;
  late final PhoneRecognizer phone;
  late final SpeechToTextInput input;
  final heard = <SpeechHeard>[];
  final ends = <SpeechEnd>[];
  final levels = <double>[];

  /// Everything the listener saw, in order.
  final log = <String>[];

  void _onHeard(SpeechHeard h) {
    heard.add(h);
    log.add('${h.isFinal ? 'final' : 'heard'}: ${h.text}');
  }

  void _onEnd(SpeechEnd e) {
    ends.add(e);
    log.add('end: ${e.name}');
  }

  void settle() => async.flushMicrotasks();

  void wait(int ms) => async.elapse(Duration(milliseconds: ms));

  /// Opens a listen: initialize, then listen.
  void start({
    bool listen = true,
    Duration tolerance = Duration.zero,
    bool Function(String words)? actNow,
  }) {
    unawaited(input.initialize());
    settle();
    if (listen) {
      this.listen(tolerance: tolerance, actNow: actNow);
      phone.beginningOfSpeech();
    }
  }

  void listen({
    void Function(SpeechHeard)? onHeard,
    void Function(SpeechEnd)? onEnd,
    Duration tolerance = Duration.zero,
    bool Function(String words)? actNow,
  }) {
    unawaited(
      input.listen(
        onHeard: onHeard ?? _onHeard,
        onEnd: onEnd ?? _onEnd,
        onLevel: levels.add,
        pauseTolerance: tolerance,
        actNow: actNow,
      ),
    );
    settle();
  }

  /// The phone's recognizer decides on its own that the person is done, as it
  /// does after about a second of quiet: it sends the final result and the
  /// listen is over on its side.
  void recognizerEndsTurn(String words) {
    phone.finalWords(words);
    phone.stopsListening();
    settle();
  }

  /// A partial result, then a short gap in which the recognizer is silent.
  void say(String words, {int then = 300}) {
    phone.partial(words);
    settle();
    wait(then);
  }

  void cancel() {
    unawaited(input.cancel());
    settle();
  }

  void close() {
    cancel();
    wait(10000);
    phone.uninstall();
  }

  List<String> get texts => heard.map((h) => h.text).toList();
  List<SpeechHeard> get finals => heard.where((h) => h.isFinal).toList();
}

void _scenario(String name, void Function(_Rig r) body) {
  test(name, () {
    fakeAsync((async) {
      final rig = _Rig(async);
      try {
        body(rig);
      } on TestFailure catch (e) {
        // Say what the listener was told, in order, with the failure.
        throw TestFailure(
          '${e.message}\nthe listener was told:\n'
          '${rig.log.map((l) => '    $l').join('\n')}',
        );
      }
      rig.close();
    });
  });
}

const _tolerance = Duration(milliseconds: 1800);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Voice mode's command listen: the person may pause in the middle of a
  // sentence. The phone's recognizer calls a quiet of about a second the end of
  // the turn and sends its final result, so a listen that took that as the end
  // cut the sentence off ("play moon", then nothing of what came after).
  group('a pause in the middle of a sentence', () {
    _scenario('P1 the recognizer ends its turn mid-sentence: the listen goes '
        'on and the rest of the sentence is heard', (r) {
      r.start(tolerance: _tolerance);
      r.say('play', then: 200);
      r.say('play moon', then: 0);
      r.wait(1200);
      r.recognizerEndsTurn('play moon');

      expect(r.ends, isEmpty, reason: 'the person has not finished');
      expect(r.finals, isEmpty);
      expect(r.phone.listens, 2, reason: 'the phone is asked to listen again');
      expect(r.phone.listening, isTrue);

      r.phone.beginningOfSpeech();
      r.say('river', then: 200);
      r.say('river tonight', then: 0);
      r.wait(1200);
      r.recognizerEndsTurn('river tonight');
      r.wait(1000);

      expect(r.finals, hasLength(1));
      expect(r.finals.single.text, 'play moon river tonight');
      expect(r.ends, [SpeechEnd.finished]);
      expect(r.log.last, 'end: finished');
    });

    _scenario('P2 the words are acted on once the person has been quiet for '
        'the tolerance, not before', (r) {
      r.start(tolerance: _tolerance);
      r.say('play moon river', then: 0);
      r.wait(1200);
      r.recognizerEndsTurn('play moon river');
      r.wait(400);
      expect(r.finals, isEmpty, reason: '1.6 s after the last word');

      r.wait(400);
      expect(r.finals, hasLength(1), reason: '2.0 s after the last word');
      expect(r.finals.single.text, 'play moon river');
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('P3 the listen stays open when the recognizer ends its turn and '
        'the person says nothing more: the caption keeps the words', (r) {
      r.start(tolerance: _tolerance);
      r.say('play moon river', then: 0);
      r.wait(1200);
      r.recognizerEndsTurn('play moon river');
      r.wait(100);

      expect(r.texts.last, 'play moon river');
      expect(r.heard.last.isFinal, isFalse);
    });

    _scenario('P4 a recognizer that does not end by itself is stopped by the '
        'app after the tolerance of quiet', (r) {
      r.start(tolerance: _tolerance);
      r.say('play moon river', then: 0);
      r.wait(1700);
      expect(r.phone.stops, 0);
      r.wait(200);
      expect(r.phone.stops, 1, reason: 'the app ends the turn itself');
      r.phone.finalWords('play moon river');
      r.settle();

      expect(r.finals.single.text, 'play moon river');
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('P5 words that keep coming keep the app from stopping the '
        'listen', (r) {
      r.start(tolerance: _tolerance);
      r.say('play', then: 1500);
      r.say('play moon', then: 1500);
      r.say('play moon river', then: 1500);
      r.say('play moon river tonight', then: 1500);

      expect(r.phone.stops, 0);
      expect(r.ends, isEmpty);
    });

    _scenario('P6 a quick command is acted on at once', (r) {
      r.start(
        tolerance: _tolerance,
        actNow: (words) => words == 'next' || words == 'pause',
      );
      r.say('next', then: 0);
      r.recognizerEndsTurn('next');

      expect(r.finals, hasLength(1));
      expect(r.finals.single.text, 'next');
      expect(r.ends, [SpeechEnd.finished]);
      expect(r.phone.listens, 1, reason: 'no listen is opened for more');
    });

    _scenario('P7 a quick command said in the quiet of the app ending the '
        'turn is also acted on at once', (r) {
      r.start(tolerance: _tolerance, actNow: (words) => words == 'next');
      r.say('next', then: 0);
      r.wait(1800);
      expect(r.phone.stops, 1);
      r.phone.finalWords('next');
      r.settle();

      expect(r.finals.single.text, 'next');
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('P8 the person speaks a long sentence in three pieces', (r) {
      r.start(tolerance: _tolerance);
      r.say('play', then: 0);
      r.say('play moon river', then: 0);
      r.wait(1200);
      r.recognizerEndsTurn('play moon river');
      r.wait(500);
      r.phone.beginningOfSpeech();
      r.say('and then', then: 0);
      r.say('and then add', then: 0);
      r.wait(1200);
      r.recognizerEndsTurn('and then add');
      r.wait(500);
      r.phone.beginningOfSpeech();
      r.say('something slow', then: 0);
      r.wait(1200);
      r.recognizerEndsTurn('something slow');
      r.wait(2000);

      expect(r.finals, hasLength(1));
      expect(
        r.finals.single.text,
        'play moon river and then add something slow',
      );
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('P9 the listen has a hard cap: a turn the recognizer ends too '
        'near the cap to wait for more is delivered at once', (r) {
      r.start(tolerance: _tolerance);
      // The person goes on for most of the listen, a word every second.
      for (var i = 0; i < 28; i++) {
        r.phone.partial('play moon river ${'and ' * (i + 1)}'.trim());
        r.settle();
        r.wait(1000);
      }
      r.wait(500);
      r.phone.partial('play moon river and again');
      r.settle();
      r.wait(500);
      // 29 s in: waiting 1.8 s after the last word would pass the 30 s cap.
      r.recognizerEndsTurn('play moon river and again');

      expect(r.finals, hasLength(1));
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('P10 a listen with no tolerance ends on the final, as before', (
      r,
    ) {
      r.start();
      r.say('play moon river', then: 0);
      r.recognizerEndsTurn('play moon river');

      expect(r.finals, hasLength(1));
      expect(r.ends, [SpeechEnd.finished]);
      expect(r.phone.listens, 1);
    });

    _scenario('P11 cancelling while the listen waits for more drops it', (r) {
      r.start(tolerance: _tolerance);
      r.say('play moon river', then: 0);
      r.wait(1200);
      r.recognizerEndsTurn('play moon river');
      r.cancel();
      r.wait(10000);

      expect(r.ends, isEmpty);
      expect(r.finals, isEmpty);
    });
  });

  // Before the person has said anything the listen waits longer than the quiet
  // allowed in the middle of a sentence.
  group('the wait before the person starts', () {
    _scenario('W1 the phone is told to wait longer than the pause tolerance', (
      r,
    ) {
      r.start(tolerance: _tolerance);

      expect(r.phone.pauseForMs, greaterThan(_tolerance.inMilliseconds));
    });

    _scenario('W2 a person who starts after three seconds is heard', (r) {
      r.start(tolerance: _tolerance);
      r.wait(3000);
      expect(r.phone.stops, 0, reason: 'still waiting for the person to start');
      r.phone.beginningOfSpeech();
      r.say('next', then: 0);
      r.recognizerEndsTurn('play next');
      r.wait(2500);

      expect(r.finals.single.text, 'play next');
    });
  });

  group('one phrase', () {
    _scenario('S1 growing partials then the final: the words are the phrase', (
      r,
    ) {
      r.start();
      r.say('play');
      r.say('play moon');
      r.say('play moon river');
      r.phone.finalWords('play moon river');
      r.settle();

      expect(r.texts, [
        'play',
        'play moon',
        'play moon river',
        'play moon river',
      ]);
      expect(r.finals, hasLength(1));
      expect(r.finals.single.confidence, 0.9);
      expect(r.log.last, 'end: finished');
      expect(r.ends, [SpeechEnd.finished]);
      expect(r.finals.single.segments, ['play moon river']);
    });

    _scenario('S1b the first word is revised: both pieces are kept, and the '
        'listener is told where the second starts', (r) {
      r.start();
      r.say('cool');
      r.say('call mum');
      r.phone.finalWords('call mum');
      r.settle();

      expect(r.finals.single.text, 'cool call mum');
      expect(r.finals.single.segments, ['cool', 'call mum']);
    });
  });

  group('a pause, then a new segment', () {
    void sayFirstSegment(_Rig r) {
      r.start();
      r.say('play');
      r.say('play moon');
      r.say('play moon river');
      // The recognizer hears the pause, then goes on with new words only.
      r.phone.endOfSpeech();
      r.wait(1200);
      r.phone.beginningOfSpeech();
    }

    _scenario('S2 partials restart with the new words only: the whole sentence '
        'is heard and sent', (r) {
      sayFirstSegment(r);
      r.say('and');
      r.say('and then');
      r.say('and then skip');
      r.phone.finalWords('and then skip');
      r.settle();

      expect(r.finals, hasLength(1));
      expect(r.finals.single.text, 'play moon river and then skip');
      // The caption never drops the first phrase once it was heard.
      final after = r.texts.skipWhile((t) => t != 'play moon river').skip(1);
      expect(after, isNotEmpty);
      for (final text in after) {
        expect(text, startsWith('play moon river'), reason: 'caption: $text');
      }
      expect(r.log.last, 'end: finished');
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('S2b the first phrase closed by an intermediate result', (r) {
      r.start();
      r.say('play');
      r.say('play moon river');
      r.phone.intermediate('play moon river');
      r.settle();
      r.wait(900);
      r.say('and then');
      r.phone.finalWords('and then skip');
      r.settle();

      expect(r.finals.single.text, 'play moon river and then skip');
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('S2c three phrases', (r) {
      sayFirstSegment(r);
      r.say('and');
      r.say('and then skip');
      r.phone.endOfSpeech();
      r.wait(1200);
      r.phone.beginningOfSpeech();
      r.say('thanks');
      r.say('thanks a lot');
      r.phone.finalWords('thanks a lot');
      r.settle();

      expect(
        r.finals.single.text,
        'play moon river and then skip thanks a lot',
      );
    });

    _scenario('S2d the final repeats the whole sentence: it is not doubled', (
      r,
    ) {
      sayFirstSegment(r);
      r.say('and');
      r.say('and then skip');
      r.phone.finalWords('play moon river and then skip');
      r.settle();

      expect(r.finals.single.text, 'play moon river and then skip');
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('S3 the recognizer ends with no final: the whole sentence is the '
        'final, once', (r) {
      sayFirstSegment(r);
      r.say('and');
      r.say('and then skip');
      r.phone.endOfSpeech();
      r.wait(8000);

      expect(r.finals, hasLength(1));
      expect(r.finals.single.text, 'play moon river and then skip');
      expect(r.log.last, 'end: finished');
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('S3b the phone stops listening at once and no final comes: the '
        'wait for a final takes the whole sentence, once', (r) {
      sayFirstSegment(r);
      r.say('and');
      r.say('and then skip', then: 0);
      r.phone.stopsListening();
      r.settle();
      r.wait(8000);

      expect(r.finals, hasLength(1));
      expect(r.finals.single.text, 'play moon river and then skip');
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('S3c words that keep coming after the phone said it stopped are '
        'not cut off', (r) {
      r.start();
      r.say('play');
      r.say('play moon', then: 0);
      r.phone.stopsListening();
      r.settle();
      // The recognizer goes on, and the wait for a final must not end it.
      r.wait(1000);
      r.say('play moon river', then: 1000);
      r.say('play moon river tonight', then: 1000);
      r.phone.finalWords('play moon river tonight');
      r.settle();

      expect(r.finals, hasLength(1));
      expect(r.finals.single.text, 'play moon river tonight');
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('S10 a pause longer than pauseFor ends the listen with what was '
        'said so far', (r) {
      r.start();
      r.say('play');
      r.say('play moon river', then: 0);
      // The plugin stops the listen after 2 s without new words; the phone's
      // recognizer then answers the stop with the final for what it heard.
      r.wait(2100);
      expect(r.phone.stops, 1);
      r.phone.finalWords('play moon river');
      r.settle();
      // Words said after the stop are not part of this listen.
      r.say('and then skip');
      r.phone.finalWords('and then skip');
      r.settle();

      expect(r.finals, hasLength(1));
      expect(r.finals.single.text, 'play moon river');
      expect(r.ends, [SpeechEnd.finished]);
    });
  });

  group('an error after words', () {
    void twoSegments(_Rig r) {
      r.start();
      r.say('play');
      r.say('play moon river');
      r.phone.endOfSpeech();
      r.wait(1200);
      r.phone.beginningOfSpeech();
      r.say('and');
      r.say('and then', then: 100);
    }

    for (final message in ['error_no_match', 'error_speech_timeout']) {
      _scenario('S4 $message after words, the phone had said it stopped: the '
          'words are delivered', (r) {
        twoSegments(r);
        r.phone.error(message);
        r.settle();
        r.wait(5000);

        expect(r.finals, hasLength(1));
        expect(r.finals.single.text, 'play moon river and then');
        expect(r.log.last, 'end: finished');
        expect(r.ends, [SpeechEnd.finished]);
      });

      _scenario('S4 $message after words, with no stop before it: the words '
          'are delivered', (r) {
        twoSegments(r);
        r.phone.errorOnly(message);
        r.settle();
        r.wait(5000);

        expect(r.finals, hasLength(1));
        expect(r.finals.single.text, 'play moon river and then');
        expect(r.ends, [SpeechEnd.finished]);
      });
    }

    _scenario('S4 one phrase then error_no_match: the phrase is delivered', (
      r,
    ) {
      r.start();
      r.say('play');
      r.say('play moon river', then: 100);
      r.phone.error('error_no_match');
      r.settle();
      r.wait(5000);

      expect(r.finals.single.text, 'play moon river');
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('S4 a real failure after words still ends failed and sends '
        'nothing', (r) {
      twoSegments(r);
      r.phone.errorOnly('error_server');
      r.settle();
      r.wait(5000);

      expect(r.finals, isEmpty);
      expect(r.ends, [SpeechEnd.failed]);
    });

    _scenario('S4 a quiet error with no words ends nothingHeard', (r) {
      r.start();
      r.phone.error('error_speech_timeout');
      r.settle();
      r.wait(5000);

      expect(r.heard, isEmpty);
      expect(r.ends, [SpeechEnd.nothingHeard]);
    });

    _scenario('S4 a real failure with no words ends failed', (r) {
      r.start();
      r.phone.errorOnly('error_audio_error');
      r.settle();

      expect(r.heard, isEmpty);
      expect(r.ends, [SpeechEnd.failed]);
    });

    _scenario('S4 an error after the final changes nothing', (r) {
      r.start();
      r.say('play moon');
      r.phone.finalWords('play moon');
      r.settle();
      r.phone.error('error_no_match');
      r.settle();
      r.wait(5000);

      expect(r.finals, hasLength(1));
      expect(r.ends, [SpeechEnd.finished]);
    });
  });

  group('the recognizer revises', () {
    _scenario('S5 a revised growing partial is neither doubled nor cut', (r) {
      r.start();
      r.say('play moon bay');
      r.say('play munbe vaa');
      r.say('play moon river tonight');
      r.phone.finalWords('play moon river tonight');
      r.settle();

      expect(r.texts, [
        'play moon bay',
        'play munbe vaa',
        'play moon river tonight',
        'play moon river tonight',
      ]);
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('S5b a revision after a new segment keeps both segments', (r) {
      r.start();
      r.say('play moon river');
      r.phone.endOfSpeech();
      r.wait(1200);
      r.phone.beginningOfSpeech();
      r.say('and then slip');
      r.say('and then skip');
      r.phone.finalWords('and then skip');
      r.settle();

      expect(r.finals.single.text, 'play moon river and then skip');
    });
  });

  group('the first word of the new segment is the first word of the last', () {
    _scenario('S6 the recognizer says the first segment is finished: the new '
        'segment is a new one', (r) {
      r.start();
      r.say('play moon river');
      r.phone.intermediate('play moon river');
      r.settle();
      r.wait(1200);
      r.say('play something else');
      r.phone.finalWords('play something else');
      r.settle();

      expect(r.finals.single.text, 'play moon river play something else');
    });

    _scenario('S6b nothing says the first segment is finished: a result that '
        'starts with the same word is taken as a revision (known limit)', (r) {
      r.start();
      r.say('play moon river');
      r.wait(1200);
      r.say('play something else');
      r.phone.finalWords('play something else');
      r.settle();

      expect(r.finals.single.text, 'play something else');
    });
  });

  group('empty results', () {
    _scenario('S7 a blank partial is not shown and does not erase the words', (
      r,
    ) {
      r.start();
      r.say('   ');
      r.say('');
      expect(r.heard, isEmpty);
      r.say('play moon');
      r.say(' ');
      r.say('play moon river');
      r.phone.finalWords('');
      r.settle();

      expect(r.texts, ['play moon', 'play moon river', 'play moon river']);
      expect(r.finals.single.text, 'play moon river');
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('S7b only blanks, then the phone stops: nothing was heard', (r) {
      r.start();
      r.say('  ');
      r.phone.stopsListening();
      r.settle();
      r.wait(5000);

      expect(r.heard, isEmpty);
      expect(r.ends, [SpeechEnd.nothingHeard]);
    });

    _scenario('S7c a blank final and nothing before it: nothing was heard', (
      r,
    ) {
      r.start();
      r.phone.finalWords('  ');
      r.settle();

      expect(r.heard, isEmpty);
      expect(r.ends, [SpeechEnd.nothingHeard]);
    });
  });

  group('cancel and the next listen', () {
    _scenario('S8 after cancel nothing more is delivered', (r) {
      r.start();
      r.say('play');
      r.say('play moon', then: 100);
      final before = r.log.length;
      r.cancel();
      expect(r.phone.cancels, 1);
      // A result and statuses that were already on their way.
      r.phone.partial('play moon river');
      r.phone.finalWords('play moon river');
      r.phone.push('notifyStatus', 'notListening');
      r.phone.push('notifyStatus', 'done');
      r.phone.errorOnly('error_no_match');
      r.settle();
      r.wait(10000);

      expect(r.log.length, before);
      expect(r.ends, isEmpty);
    });

    _scenario('S8b cancel from inside the final delivers no end', (r) {
      r.start(listen: false);
      var cancelled = false;
      final ends = <SpeechEnd>[];
      // A listener that cancels as soon as it has the final, as the voice
      // controller does when it sends the sentence.
      r.listen(
        onHeard: (h) {
          if (h.isFinal) {
            cancelled = true;
            unawaited(r.input.cancel());
          }
        },
        onEnd: ends.add,
      );
      r.phone.beginningOfSpeech();
      r.say('hello');
      r.phone.finalWords('hello there');
      r.settle();
      r.wait(5000);

      expect(cancelled, isTrue);
      expect(ends, isEmpty);
    });

    _scenario('S8c a listen begun from inside the final is not ended by it', (
      r,
    ) {
      r.start(listen: false);
      final firstEnds = <SpeechEnd>[];
      final secondEnds = <SpeechEnd>[];
      final secondHeard = <SpeechHeard>[];
      r.listen(
        onHeard: (h) {
          if (!h.isFinal) return;
          // As a controller does: it is done with this listen and begins the
          // next one while the final is still being delivered.
          unawaited(r.input.cancel());
          unawaited(
            r.input.listen(onHeard: secondHeard.add, onEnd: secondEnds.add),
          );
        },
        onEnd: firstEnds.add,
      );
      r.phone.beginningOfSpeech();
      r.say('hello');
      r.phone.finalWords('hello there');
      r.settle();

      expect(firstEnds, isEmpty);
      expect(secondEnds, isEmpty, reason: 'the first final ended the second');
      // The second listen goes on as its own.
      r.phone.beginningOfSpeech();
      r.say('stop');
      r.phone.finalWords('stop');
      r.settle();
      expect(secondHeard.map((h) => h.text), ['stop', 'stop']);
      expect(secondEnds, [SpeechEnd.finished]);
    });

    _scenario('S9 a second listen starts clean after the first finished', (r) {
      r.start();
      r.say('play');
      r.say('play moon river');
      r.phone.endOfSpeech();
      r.wait(1200);
      r.phone.beginningOfSpeech();
      r.say('and then skip');
      r.phone.finalWords('and then skip');
      r.settle();
      expect(r.ends, [SpeechEnd.finished]);
      // The controller cancels once it has the final, then listens again.
      r.cancel();
      r.heard.clear();
      r.listen();
      r.phone.beginningOfSpeech();
      r.say('stop');
      r.say('stop the music');
      r.phone.finalWords('stop the music');
      r.settle();

      expect(r.texts, ['stop', 'stop the music', 'stop the music']);
      expect(r.ends, [SpeechEnd.finished, SpeechEnd.finished]);
    });

    _scenario('S9b a second listen after a cancel starts clean', (r) {
      r.start();
      r.say('play moon river');
      r.say('play moon river now', then: 100);
      r.cancel();
      r.heard.clear();
      r.listen();
      r.phone.beginningOfSpeech();
      r.say('stop');
      r.phone.finalWords('stop');
      r.settle();

      expect(r.texts, ['stop', 'stop']);
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('S9d a listen straight after a finished one, with no cancel '
        'between, starts clean', (r) {
      r.start();
      r.say('play');
      r.say('play moon river');
      r.phone.endOfSpeech();
      r.wait(1200);
      r.phone.beginningOfSpeech();
      r.say('and then skip');
      r.phone.finalWords('and then skip');
      r.settle();
      expect(r.ends, [SpeechEnd.finished]);
      r.phone.stopsListening();
      r.settle();
      r.heard.clear();
      r.listen();
      r.phone.beginningOfSpeech();
      r.say('stop');
      r.phone.finalWords('stop');
      r.settle();

      expect(r.texts, ['stop', 'stop']);
      expect(r.ends, [SpeechEnd.finished, SpeechEnd.finished]);
    });

    _scenario('S9e a listen after one that failed starts clean', (r) {
      r.start();
      r.say('play moon river');
      r.say('play moon river now', then: 100);
      r.phone.error('error_server');
      r.settle();
      expect(r.ends, [SpeechEnd.failed]);
      r.heard.clear();
      r.listen();
      r.phone.beginningOfSpeech();
      r.say('stop');
      r.phone.finalWords('stop');
      r.settle();

      expect(r.texts, ['stop', 'stop']);
      expect(r.ends, [SpeechEnd.failed, SpeechEnd.finished]);
    });

    _scenario('S9c a second listen after a listen that ended nothingHeard is '
        'clean', (r) {
      r.start();
      r.say('  ');
      r.phone.stopsListening();
      r.settle();
      expect(r.ends, [SpeechEnd.nothingHeard]);
      r.listen();
      r.phone.beginningOfSpeech();
      r.say('stop');
      r.phone.finalWords('stop');
      r.settle();

      expect(r.texts, ['stop', 'stop']);
    });
  });

  group('one final, one end', () {
    _scenario(
      'a late final after the wait for a final is not delivered twice',
      (r) {
        r.start();
        r.say('play moon river', then: 0);
        r.phone.stopsListening();
        r.settle();
        r.wait(3000);
        final finalsSoFar = r.finals.length;
        r.phone.finalWords('play moon river');
        r.settle();
        r.wait(3000);

        expect(finalsSoFar, 1);
        expect(r.finals, hasLength(1));
        expect(r.ends, [SpeechEnd.finished]);
      },
    );

    _scenario(
      'words that arrive after the end are not delivered, whatever ended it',
      (r) {
        r.start();
        r.say('play moon', then: 0);
        // The phone stops and no final comes: the wait for one ends the listen.
        r.phone.stopsListening();
        r.settle();
        r.wait(2000);
        expect(r.ends, [SpeechEnd.finished]);
        final told = r.log.length;
        r.phone.partial('play moon river');
        r.phone.intermediate('play moon river');
        r.phone.error('error_no_match');
        r.phone.push('notifyStatus', 'notListening');
        r.settle();
        r.wait(10000);

        expect(r.log.length, told);
        expect(r.ends, [SpeechEnd.finished]);
      },
    );

    _scenario('the sound level still reaches the listener', (r) {
      r.start();
      r.phone.level(5);
      r.settle();

      expect(r.levels, [closeTo(0.58, 0.01)]);
    });
  });

  // The phone's recognizer can turn a listen away: it still counts itself as
  // listening after the last session, so it answers false and says nothing.
  // The plugin ignores that answer, so the app would wait for a listen that
  // never started, for ever.
  group('a listen the phone turns away', () {
    _scenario('it is asked again at once, and that listen is the one heard', (
      r,
    ) {
      r.phone.refuse = 1;
      r.start();
      r.wait(700);

      expect(r.phone.refused, 1);
      expect(r.phone.listens, 1, reason: 'asked again, and accepted');
      expect(r.phone.listening, isTrue);
      r.phone.beginningOfSpeech();
      r.say('play moon', then: 0);
      r.phone.endOfSpeech();
      r.phone.finalWords('play moon');
      r.settle();
      expect(r.finals.single.text, 'play moon');
      expect(r.ends, [SpeechEnd.finished]);
    });

    _scenario('a phone that keeps turning it away ends the listen as failed', (
      r,
    ) {
      r.phone.refuse = 5;
      r.start();
      r.wait(3000);

      expect(r.phone.listens, 0);
      expect(r.ends, [SpeechEnd.failed], reason: 'the app is told, once');
    });

    _scenario('a listen that did start is not asked again', (r) {
      r.start();
      r.wait(3000);

      expect(r.phone.listens, 1);
      expect(r.phone.refused, 0);
    });

    _scenario('a listen cancelled while it waits is not asked again', (r) {
      r.phone.refuse = 1;
      r.start();
      r.wait(100);
      r.cancel();
      r.wait(3000);

      expect(r.phone.listens, 0);
      expect(r.ends, isEmpty);
    });
  });
}
