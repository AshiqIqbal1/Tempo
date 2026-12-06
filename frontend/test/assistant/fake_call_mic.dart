import 'dart:async';

import 'package:tempo/src/assistant/call_mic.dart';

/// The video call microphone, played by the test. It follows the native side:
/// a start that succeeds holds the microphone until [cancel] is called or the
/// recognizer ends the listen by itself (a final result with its status, or an
/// error), the way CallMicChannel.kt releases it.
///
/// [stop] on its own does not release it: the recognizer still owes its final
/// result, so the test sends that with [finishWith].
class FakeCallMic implements CallMic {
  FakeCallMic({this.answer = CallMicStart.started});

  /// What the next [start] says. A throwing start is [startThrows].
  CallMicStart answer;
  bool startThrows = false;

  /// Completes [start] only when the test says so, to cancel during it.
  Completer<CallMicStart>? startGate;

  int starts = 0;
  int stops = 0;
  int cancels = 0;
  Duration? pauseFor;
  Duration? listenFor;
  CallMicListener? _listener;

  /// The microphone is open: a start succeeded and nothing released it yet.
  bool held = false;

  @override
  Future<CallMicStart> start({
    required CallMicListener listener,
    required Duration pauseFor,
    required Duration listenFor,
  }) async {
    starts++;
    this.pauseFor = pauseFor;
    this.listenFor = listenFor;
    if (startThrows) throw StateError('no channel');
    final gate = startGate;
    final result = gate == null ? answer : await gate.future;
    if (result == CallMicStart.started) {
      held = true;
      _listener = listener;
    }
    return result;
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    held = false;
    _listener = null;
  }

  void partial(String words, {double confidence = 0.9}) =>
      _listener?.onResult(CallMicResult(words: words, confidence: confidence));

  /// A piece the recognizer marks as finished (more may follow after a pause).
  void intermediate(String words, {double confidence = 0.9}) =>
      _listener?.onResult(
        CallMicResult(words: words, confidence: confidence, segmentDone: true),
      );

  /// The final result, then the statuses, then the native side lets go.
  void finishWith(String words, {double confidence = 0.9}) {
    final l = _listener;
    l?.onResult(
      CallMicResult(words: words, confidence: confidence, isFinal: true),
    );
    l?.onStatus('notListening');
    l?.onStatus('done');
    _release();
  }

  /// The listen ends with nothing, and the native side lets go.
  void finishEmpty() {
    final l = _listener;
    l?.onStatus('notListening');
    l?.onStatus('doneNoResult');
    _release();
  }

  /// An error. The native side sends the error alone, with no status first,
  /// and lets go.
  void error(String message) {
    final l = _listener;
    l?.onError(message);
    _release();
  }

  void level(double raw) => _listener?.onLevel(raw);

  void _release() {
    held = false;
    _listener = null;
  }
}
