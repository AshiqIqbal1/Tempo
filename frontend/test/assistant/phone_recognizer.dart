import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart' show TestDefaultBinaryMessenger;
import 'package:speech_to_text/speech_recognition_result.dart' show ResultType;

// The Android half of the speech_to_text plugin, played over the plugin's real
// platform channel, so that SpeechToTextInput (and the transcript it keeps)
// runs unchanged. It follows SpeechToTextPlugin.kt: results are forwarded as
// they come (partial 0, intermediate 1, final 2), onEndOfSpeech starts a
// pauseFor timer that reports notListening and done, an error reports
// notListening and done first and the error after, and stop or cancel report
// notListening and done.

const speechChannelName = 'plugin.csdcorp.com/speech_to_text';
const speechChannel = MethodChannel(speechChannelName);

class PhoneRecognizer {
  PhoneRecognizer(this._messenger);

  final TestDefaultBinaryMessenger _messenger;
  bool listening = false;
  bool resultSent = false;
  int pauseForMs = 1000;
  int listens = 0;
  int stops = 0;
  int cancels = 0;

  /// How many of the next listens the phone turns away without a word: it
  /// still counts itself as listening, so it answers false and sends no
  /// status, no error and no end. The plugin's Dart side ignores that answer.
  int refuse = 0;
  int refused = 0;
  Timer? _endOfSpeechTimer;

  void install() => _messenger.setMockMethodCallHandler(speechChannel, _handle);

  void uninstall() => _messenger.setMockMethodCallHandler(speechChannel, null);

  Future<Object?> _handle(MethodCall call) async {
    switch (call.method) {
      case 'has_permission':
        return true;
      case 'initialize':
        return true;
      case 'locales':
        return <String>[];
      case 'listen':
        if (refuse > 0) {
          refuse--;
          refused++;
          return false;
        }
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
    unawaited(
      _messenger.handlePlatformMessage(speechChannelName, data, (_) {}),
    );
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
