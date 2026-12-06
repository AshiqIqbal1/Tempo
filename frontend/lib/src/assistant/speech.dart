import 'dart:async';
import 'dart:collection';

import 'package:tempo/src/assistant/sentence_splitter.dart';

/// A voice the phone can speak with.
class SpeechVoice {
  const SpeechVoice({
    required this.name,
    required this.locale,
    this.quality,
    this.networkRequired,
  });

  /// The engine's own name for it, which is what selects it.
  final String name;

  /// Such as `en-US`.
  final String locale;

  /// What the engine says of its quality ("very high", "high", "normal",
  /// "low", "very low" or "unknown"), or null when it says nothing. Not part
  /// of [==], so a voice kept by name and locale still matches.
  final String? quality;

  /// Whether the voice needs a network connection, or null when the engine
  /// does not say. Not part of [==].
  final bool? networkRequired;

  @override
  bool operator ==(Object other) =>
      other is SpeechVoice && other.name == name && other.locale == locale;

  @override
  int get hashCode => Object.hash(name, locale);
}

/// Something that speaks: the phone's own voices today, a hosted voice later.
/// Screens use this, so none of them changes when the engine does.
abstract class SpeechClient {
  /// Speaks [text] and completes when it has been said, or was stopped.
  Future<void> speak(String text);

  /// Silences the voice at once.
  Future<void> stop();

  /// The voices available, best first. Empty when the phone has none.
  Future<List<SpeechVoice>> voices();

  /// Chooses the voice to speak with, or the phone's default for null.
  Future<void> useVoice(SpeechVoice? voice);
}

/// Speaks sentences one after another as they arrive, so a reply starts at its
/// first finished sentence. Stopping drops everything that was waiting.
class SpeechQueue {
  SpeechQueue(
    this._client, {
    this.onStarted,
    this.onSentence,
    this.onIdle,
    this.onError,
    this.sentenceLimit = defaultSentenceLimit,
  });

  final SpeechClient _client;

  /// The first sentence of a run began to be spoken.
  final void Function()? onStarted;

  /// A sentence began to be spoken: its text as said, without markdown marks.
  final void Function(String sentence)? onSentence;

  /// The last waiting sentence has been spoken. Not called when the speech
  /// was stopped.
  final void Function()? onIdle;

  /// A sentence could not be spoken. The queue moves on to the next.
  final void Function(Object error)? onError;

  /// How long one sentence may take before it is given up on.
  final Duration Function(String text) sentenceLimit;

  static Duration defaultSentenceLimit(String text) =>
      Duration(seconds: 10 + text.length ~/ 6);

  final Queue<String> _pending = Queue();
  final List<Completer<void>> _waiters = [];
  Timer? _guard;
  int _serial = 0;
  int? _active;
  bool _runStarted = false;

  /// A sentence is being spoken or waiting.
  bool get busy => _active != null || _pending.isNotEmpty;

  /// Completes when nothing is being spoken or waiting: after the last
  /// sentence, or after [stop].
  Future<void> get drained {
    if (!busy) return Future.value();
    final waiter = Completer<void>();
    _waiters.add(waiter);
    return waiter.future;
  }

  /// Queues [sentence] to be spoken, without its markdown marks. Text with
  /// nothing to say is dropped.
  void add(String sentence) {
    final text = speakableText(sentence);
    if (text.isEmpty) return;
    _pending.add(text);
    _next();
  }

  /// Stops the voice and drops the sentences that were waiting.
  Future<void> stop() async {
    final speaking = _active != null;
    _pending.clear();
    _active = null;
    _runStarted = false;
    _guard?.cancel();
    _release();
    if (speaking) await _client.stop();
  }

  void _next() {
    if (_active != null || _pending.isEmpty) return;
    if (!_runStarted) {
      _runStarted = true;
      onStarted?.call();
    }
    final text = _pending.removeFirst();
    final mine = ++_serial;
    _active = mine;
    onSentence?.call(text);
    _guard?.cancel();
    _guard = Timer(sentenceLimit(text), () {
      onError?.call(TimeoutException('A sentence took too long to say.'));
      unawaited(_client.stop());
      _finished(mine);
    });
    Future<void> speaking;
    try {
      speaking = _client.speak(text);
    } on Object catch (e) {
      speaking = Future.error(e);
    }
    speaking.then(
      (_) => _finished(mine),
      onError: (Object e) {
        onError?.call(e);
        _finished(mine);
      },
    );
  }

  void _finished(int serial) {
    if (_active != serial) return;
    _active = null;
    _guard?.cancel();
    if (_pending.isNotEmpty) {
      _next();
      return;
    }
    _runStarted = false;
    _release();
    onIdle?.call();
  }

  void _release() {
    final waiting = List.of(_waiters);
    _waiters.clear();
    for (final w in waiting) {
      w.complete();
    }
  }
}
