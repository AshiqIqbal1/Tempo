import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speech_to_text/speech_recognition_result.dart' show ResultType;
import 'package:speech_to_text/speech_to_text.dart';
import 'package:tempo/src/assistant/device_voice.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

// SpeechToTextInput, driven the way the phone drives it: the real
// speech_to_text plugin (Dart side, unchanged) over its real platform channel,
// with the Android half played by _Phone. _Phone follows SpeechToTextPlugin.kt:
// results are forwarded as they come (partial 0, intermediate 1, final 2),
// onEndOfSpeech starts a pauseFor timer that reports notListening and done,
// an error reports notListening and done first and the error after, and
// stop or cancel report notListening and done. What it cannot say is what the
// phone's real recognizer sends after a pause; the scenarios use the shapes
// that recognizers are known to be able to send, and the results below hold
// for those shapes.

const _channelName = 'plugin.csdcorp.com/speech_to_text';
const _channel = MethodChannel(_channelName);

class _Phone {
  _Phone(this._messenger);

  final TestDefaultBinaryMessenger _messenger;
  bool listening = false;
  bool resultSent = false;
  int pauseForMs = 1000;
  int listens = 0;
  int stops = 0;
  int cancels = 0;
  Timer? _endOfSpeechTimer;

  void install() => _messenger.setMockMethodCallHandler(_channel, _handle);

  void uninstall() => _messenger.setMockMethodCallHandler(_channel, null);

  Future<Object?> _handle(MethodCall call) async {
    switch (call.method) {
      case 'has_permission':
        return true;
      case 'initialize':
        return true;
      case 'locales':
        return <String>[];
      case 'listen':
        if (listening) return false;
        listens++;
        final args = call.arguments as Map<Object?, Object?>;
        pauseForMs = (args['pauseFor'] as int?) ?? 1000;
        listening = true;
        resultSent = false;
        push('notifyStatus', 'listening');
        return true;
      case 'stop':
        stops++;
        if (!listening) return false;
        _notListening();
        return true;
      case 'cancel':
        cancels++;
        if (!listening) return false;
        _notListening();
        return true;
    }
    return null;
  }

  /// What the plugin's notifyListening(false) sends.
  void _notListening() {
    listening = false;
    _endOfSpeechTimer?.cancel();
    _endOfSpeechTimer = null;
    push('notifyStatus', 'notListening');
    push('notifyStatus', resultSent ? 'done' : 'doneNoResult');
  }

  /// Sends one callback from the phone to Dart, as the Kotlin side does.
  void push(String method, Object? arguments) {
    final data = const StandardMethodCodec().encodeMethodCall(
      MethodCall(method, arguments),
    );
    unawaited(_messenger.handlePlatformMessage(_channelName, data, (_) {}));
  }

  void _text(String words, int type, double confidence) {
    resultSent = true;
    push(
      'textRecognition',
      jsonEncode({
        'alternates': [
          {'recognizedWords': words, 'confidence': confidence},
        ],
        'resultType': type,
      }),
    );
  }

  void partial(String words, {double confidence = 0.9}) =>
      _text(words, ResultType.partial.value, confidence);

  /// A partial the recognizer marks as finished (the bundle has final_result).
  void intermediate(String words, {double confidence = 0.9}) =>
      _text(words, ResultType.intermediate.value, confidence);

  void finalWords(String words, {double confidence = 0.9}) =>
      _text(words, ResultType.finalResult.value, confidence);

  /// onEndOfSpeech: after pauseFor with no new speech the plugin reports that
  /// the phone is no longer listening.
  void endOfSpeech() {
    _endOfSpeechTimer?.cancel();
    _endOfSpeechTimer = Timer(Duration(milliseconds: pauseForMs), () {
      _endOfSpeechTimer = null;
      if (listening) _notListening();
    });
  }

  void beginningOfSpeech() {
    _endOfSpeechTimer?.cancel();
    _endOfSpeechTimer = null;
  }

  /// onError while listening: the status goes out first, the error after.
  void error(String message) {
    if (listening) _notListening();
    errorOnly(message);
  }

  /// onError when the plugin had already said it is not listening.
  void errorOnly(String message) {
    push('notifyError', jsonEncode({'errorMsg': message, 'permanent': true}));
  }

  /// The phone says it stopped listening, with no error and no result.
  void stopsListening() {
    if (listening) _notListening();
  }

  void level(double rms) => push('soundLevelChange', rms);
}

class _Rig {
  _Rig(this.async) {
    phone = _Phone(
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger,
    )..install();
    input = SpeechToTextInput(SpeechToText.withMethodChannel());
  }

  final FakeAsync async;
  late final _Phone phone;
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
  void start({bool listen = true}) {
    unawaited(input.initialize());
    settle();
    if (listen) {
      this.listen();
      phone.beginningOfSpeech();
    }
  }

  void listen({
    void Function(SpeechHeard)? onHeard,
    void Function(SpeechEnd)? onEnd,
  }) {
    unawaited(
      input.listen(
        onHeard: onHeard ?? _onHeard,
        onEnd: onEnd ?? _onEnd,
        onLevel: levels.add,
      ),
    );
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
}
