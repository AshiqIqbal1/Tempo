import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// The video call microphone: the app captures the audio itself with Android's
// video call source (VOICE_COMMUNICATION, which applies the phone's echo
// cancellation and noise suppression and is tuned for a voice that is not held
// up to the phone) and hands it to the phone's own recognizer. The audio goes
// nowhere new: it is never stored, and only the recognizer SpeechToTextInput
// already uses ever receives it.
//
// Everything that decides something (which mode a listen uses, the retry in the
// old mode, letting the microphone go) is in SpeechToTextInput and is tested
// there with a fake of [CallMic]. [NativeCallMic] below only carries the calls
// to CallMicChannel.kt. Whether a phone's recognizer accepts the supplied audio
// can only be checked on that phone.

/// How the phone answered a start.
enum CallMicStart {
  /// The microphone is open and the recognizer is listening to it.
  started,

  /// Android older than 13, where a recognizer cannot be given audio.
  belowApi33,

  /// The microphone could not be opened or is not allowed.
  micUnavailable,

  /// The phone has no recognition service.
  noService,

  /// Anything else, including the app having no native half.
  failed,
}

/// One result from the recognizer, as the plugin reports them.
class CallMicResult {
  const CallMicResult({
    required this.words,
    this.confidence = -1,
    this.isFinal = false,
    this.segmentDone = false,
  });

  final String words;

  /// Zero or less when the recognizer did not say.
  final double confidence;

  /// The recognizer's last word on the sentence.
  final bool isFinal;

  /// A piece the recognizer marked finished: more may follow after a pause.
  final bool segmentDone;
}

/// Where the phone sends what the recognizer says while the video call
/// microphone is open.
class CallMicListener {
  const CallMicListener({
    required this.onResult,
    required this.onStatus,
    required this.onError,
    required this.onLevel,
  });

  final void Function(CallMicResult result) onResult;

  /// `notListening`, `done` or `doneNoResult`, as the plugin names them.
  final void Function(String status) onStatus;

  /// An error named as the plugin names it (`error_audio_error`, ...). Sent on
  /// its own, with no status before it.
  final void Function(String error) onError;

  /// The recognizer's sound level in decibels, about -2 to 10.
  final void Function(double level) onLevel;
}

/// The video call microphone and a recognizer fed from it.
abstract class CallMic {
  /// Opens the microphone and starts the recognizer on it. Anything but
  /// [CallMicStart.started] means nothing is open and nothing was started.
  Future<CallMicStart> start({
    required CallMicListener listener,
    required Duration pauseFor,
    required Duration listenFor,
  });

  /// Ends the audio, so the recognizer finishes and sends what it heard. The
  /// microphone is let go when it has.
  Future<void> stop();

  /// Abandons the listen and lets the microphone go at once. Safe at any time,
  /// and when nothing is open.
  Future<void> cancel();
}

/// Whether a recognizer error before any words means it would not take the
/// audio it was given (a refused source, a recognizer that dropped the
/// connection), so that listening the old way may work. Silence, no match, a
/// busy recognizer, the network and the language are not about the audio.
bool callMicRejected(String error) => switch (error) {
  'error_audio_error' ||
  'error_client' ||
  'error_server' ||
  'error_server_disconnected' => true,
  _ => false,
};

/// How SpeechToTextInput uses the video call microphone: the port, whether the
/// Settings switch is on (read at every listen), and where the one line saying
/// which mode a listen used goes. The line carries no words.
class CallMicMode {
  const CallMicMode({required this.mic, required this.enabled, this.log});

  final CallMic mic;
  final bool Function() enabled;
  final void Function(String line)? log;
}

/// The video call microphone as the app uses it: on Android only, the other
/// platforms have no native half. The log line (the plugin's `debugPrint`, so
/// `adb logcat` shows it) says which mode a listen used and carries no words.
CallMicMode? appCallMicMode({required bool Function() enabled}) =>
    defaultTargetPlatform == TargetPlatform.android
    ? CallMicMode(mic: NativeCallMic(), enabled: enabled, log: debugPrint)
    : null;

/// [CallMic] over CallMicChannel.kt. Keep the channel name and the messages in
/// step with it.
class NativeCallMic implements CallMic {
  NativeCallMic([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel(channelName) {
    _channel.setMethodCallHandler(_fromPhone);
  }

  static const channelName = 'tempo/call_mic';

  final MethodChannel _channel;
  CallMicListener? _listener;

  @override
  Future<CallMicStart> start({
    required CallMicListener listener,
    required Duration pauseFor,
    required Duration listenFor,
  }) async {
    _listener = listener;
    try {
      final answer = await _channel.invokeMethod<Object?>('start', {
        'pauseForMs': pauseFor.inMilliseconds,
        'listenForMs': listenFor.inMilliseconds,
      });
      final start = switch (answer) {
        'started' => CallMicStart.started,
        'below_api_33' => CallMicStart.belowApi33,
        'mic_unavailable' => CallMicStart.micUnavailable,
        'no_service' => CallMicStart.noService,
        _ => CallMicStart.failed,
      };
      if (start != CallMicStart.started) _listener = null;
      return start;
    } on Object {
      _listener = null;
      return CallMicStart.failed;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on Object {
      // Nothing is open.
    }
  }

  @override
  Future<void> cancel() async {
    _listener = null;
    try {
      await _channel.invokeMethod<void>('cancel');
    } on Object {
      // Nothing is open.
    }
  }

  Future<Object?> _fromPhone(MethodCall call) async {
    final l = _listener;
    if (l == null) return null;
    final a = call.arguments;
    switch (call.method) {
      case 'result':
        if (a is! Map) return null;
        final words = a['words'];
        if (words is! String) return null;
        final confidence = a['confidence'];
        l.onResult(
          CallMicResult(
            words: words,
            confidence: confidence is num ? confidence.toDouble() : -1,
            isFinal: a['final'] == true,
            segmentDone: a['segmentDone'] == true,
          ),
        );
      case 'status':
        if (a is String) l.onStatus(a);
      case 'error':
        if (a is String) l.onError(a);
      case 'level':
        if (a is num) l.onLevel(a.toDouble());
    }
    return null;
  }
}
