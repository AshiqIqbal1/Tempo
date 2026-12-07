import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:tempo/src/assistant/call_mic.dart';
import 'package:tempo/src/assistant/speech.dart';
import 'package:tempo/src/assistant/speech_transcript.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

// The classes here are thin wrappers over the phone: the recognizer, the
// phone's own voices, the microphone permission and the audio session. They
// hold no logic worth a test; everything that decides something is behind the
// interfaces in voice_ports.dart and speech.dart and is tested there. The one
// exception is the recognizer's results, which are put together by
// speech_transcript.dart and tested through the plugin's own channel in
// speech_input_test.dart. How they behave on a real phone has to be checked on
// a phone.

/// [SpeechInput] over the phone's recognizer (`speech_to_text`). Audio goes to
/// the system recognizer, never to the Tempo server.
///
/// What the recognizer sends is not always the whole sentence: after a pause
/// it may start again with only the new words, and it may end with an error or
/// a status and no final result. [SpeechTranscript] keeps the segments, so
/// every [SpeechHeard] carries everything said in the listen so far, and a
/// listen that ends after words delivers them instead of dropping them.
///
/// With a [CallMicMode] and its Settings switch on, a listen first tries the
/// video call microphone (call_mic.dart): the app captures the audio itself
/// and the same recognizer is fed from it. It listens the old way, in the same
/// listen, when that cannot start (Android older than 13, the microphone could
/// not be opened, no recognition service) and when the recognizer refuses the
/// audio before hearing anything. Either failure is remembered until the app
/// is closed, so it is not tried again. The video call microphone is let go on
/// every way a listen can end.
class SpeechToTextInput implements SpeechInput {
  SpeechToTextInput([
    SpeechToText? recognizer,
    CallMicMode? callMic,
    Duration startGuard = const Duration(milliseconds: 900),
  ]) : _stt = recognizer ?? SpeechToText(),
       _mic = callMic,
       _startGuard = startGuard {
    _micListener = CallMicListener(
      onResult: (r) => _hear(
        r.words,
        r.confidence,
        isFinal: r.isFinal,
        segmentDone: r.segmentDone,
      ),
      onStatus: _onStatus,
      onError: _onMicError,
      onLevel: _onMicLevel,
    );
  }

  final SpeechToText _stt;
  final CallMicMode? _mic;

  /// How long a listen has to say that it started, before it is taken that
  /// the phone turned it away.
  final Duration _startGuard;

  /// The phone's recognizer has said that the listen started, or has sent
  /// something, so it did not turn the listen away.
  bool _began = false;
  Timer? _startTimer;

  /// How many times this listen was asked for again after being turned away.
  int _refusals = 0;
  late final CallMicListener _micListener;

  /// A listen has the video call microphone open, or is opening it.
  bool _micLive = false;

  /// The current listen runs on the video call microphone (it has started).
  bool _inMic = false;

  /// The video call microphone did not work on this phone this session.
  bool _micFailed = false;
  void Function(double level)? _onLevel;
  bool _ready = false;
  void Function(SpeechHeard)? _onHeard;

  /// Null when no listen is going: before the first one, after it ended, or
  /// after a cancel. Whatever the recognizer sends then is dropped.
  void Function(SpeechEnd)? _onEnd;
  final _said = SpeechTranscript();
  int _listenId = 0;
  Timer? _finalGuard;

  @override
  Future<bool> initialize() async {
    if (_ready) return true;
    try {
      _ready = await _stt.initialize(
        onError: _onError,
        onStatus: _onStatus,
        finalTimeout: const Duration(milliseconds: 1500),
      );
    } on Object {
      _ready = false;
    }
    return _ready;
  }

  @override
  Future<void> listen({
    required void Function(SpeechHeard heard) onHeard,
    required void Function(SpeechEnd end) onEnd,
    void Function(double level)? onLevel,
    Duration pauseTolerance = Duration.zero,
    bool Function(String words)? actNow,
  }) async {
    _listenId++;
    final id = _listenId;
    _onHeard = onHeard;
    _onEnd = onEnd;
    _onLevel = onLevel;
    _said.clear();
    _finalGuard?.cancel();
    _startTimer?.cancel();
    _refusals = 0;
    _tolerance = pauseTolerance;
    _actNow = actNow;
    _resetTurn();
    if (_waitsForQuiet) {
      // The hard cap: the last moment a listen may still wait for more words,
      // and the moment it is stopped whatever is going on.
      _nearCap = Timer(_listenFor - _tolerance, () => _isNearCap = true);
      _hardCap = Timer(_listenFor, _capReached);
    }
    if (_micLive) {
      // An earlier listen still holds the microphone.
      _micLive = false;
      _inMic = false;
      await _mic?.mic.cancel();
      if (id != _listenId) return;
    }
    // No await unless the video call microphone is going to be tried: the old
    // way starts in the same turn, as it always did.
    if (_wantCallMic()) {
      if (await _startCallMic(id)) return;
      // Cancelled while the video call microphone was starting.
      if (id != _listenId) return;
    }
    await _listenClassic();
  }

  static const _pauseFor = Duration(seconds: 2);
  static const _listenFor = Duration(seconds: 30);

  /// How long a listen with a pause tolerance waits for the person to start.
  /// The recognizer is told this as its quiet, so it does not end the turn
  /// before the app does; the quiet after words is the app's, [_tolerance].
  static const _startWait = Duration(seconds: 5);

  /// How long the person may be quiet after a word before the turn is over,
  /// or zero when the recognizer decides.
  Duration _tolerance = Duration.zero;
  bool Function(String words)? _actNow;
  bool get _waitsForQuiet => _tolerance > Duration.zero;

  /// What the recognizer is told is the longest quiet.
  Duration get _quietFor => _waitsForQuiet ? _startWait : _pauseFor;

  /// Runs while the person is quiet after a word; when it ends the turn is
  /// over. Restarted by every change of words.
  Timer? _quiet;
  Timer? _nearCap;
  Timer? _hardCap;

  /// Too near the end of the listen to wait for more words.
  bool _isNearCap = false;

  /// The recognizer ended its turn before the person was done, and the listen
  /// is open again, waiting for more words or for the quiet to be long enough.
  bool _lingering = false;

  /// The app asked the recognizer to stop, so its final result is the end.
  bool _stopRequested = false;

  void _resetTurn() {
    _quiet?.cancel();
    _nearCap?.cancel();
    _hardCap?.cancel();
    _isNearCap = false;
    _lingering = false;
    _stopRequested = false;
  }

  /// Whether this listen should try the video call microphone. When not, says
  /// why in the log.
  bool _wantCallMic() {
    final mode = _mic;
    if (mode == null) return false;
    final why = !mode.enabled()
        ? 'setting_off'
        : _micFailed
        ? 'session_failed'
        : null;
    if (why != null) mode.log?.call('tempo-mic: mode=classic reason=$why');
    return why == null;
  }

  /// Starts the listen on the video call microphone. False means it did not
  /// start and the listen should go the old way.
  Future<bool> _startCallMic(int id) async {
    final mode = _mic!;
    void classic(String reason) =>
        mode.log?.call('tempo-mic: mode=classic reason=$reason');
    _micLive = true;
    CallMicStart result;
    try {
      result = await mode.mic.start(
        listener: _micListener,
        pauseFor: _quietFor,
        listenFor: _listenFor,
      );
    } on Object {
      result = CallMicStart.failed;
    }
    if (id != _listenId) {
      // Cancelled meanwhile: whatever opened is closed again.
      if (result == CallMicStart.started) await mode.mic.cancel();
      return true;
    }
    if (result == CallMicStart.started) {
      _inMic = true;
      mode.log?.call('tempo-mic: mode=video_call');
      return true;
    }
    _micLive = false;
    _micFailed = true;
    classic(switch (result) {
      CallMicStart.belowApi33 => 'below_api_33',
      CallMicStart.micUnavailable => 'mic_unavailable',
      CallMicStart.noService => 'no_service',
      _ => 'start_failed',
    });
    return false;
  }

  Future<void> _listenClassic() async {
    _began = false;
    final id = _listenId;
    try {
      await _stt.listen(
        onResult: _onResult,
        onSoundLevelChange: _onLevel == null
            ? null
            : (level) => _onLevel?.call(_levelOf(level)),
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          listenMode: ListenMode.dictation,
          listenFor: _listenFor,
          pauseFor: _quietFor,
        ),
      );
    } on Object {
      _end(SpeechEnd.failed);
      return;
    }
    _watchStart(id);
  }

  /// The phone's recognizer turns a listen away when it still counts itself as
  /// listening after the last session: it answers no, and says nothing else,
  /// and the plugin ignores the answer. The listen would wait for ever for a
  /// recognizer that never started. A listen that has not said it started by
  /// the end of the guard is asked for again, once, after the recognizer is
  /// told to let go; if that is turned away too, the listen ends as failed and
  /// the listener asks again.
  void _watchStart(int id) {
    _startTimer?.cancel();
    if (_began || id != _listenId || _onEnd == null) return;
    _startTimer = Timer(_startGuard, () => unawaited(_turnedAway(id)));
  }

  Future<void> _turnedAway(int id) async {
    if (_began || id != _listenId || _onEnd == null) return;
    if (_refusals >= 1) {
      // A listen that waits for more words has some to hand over.
      if (_lingering) {
        _deliverFinal();
      } else {
        _end(SpeechEnd.failed);
      }
      return;
    }
    _refusals++;
    try {
      await _stt.cancel();
    } on Object {
      // Already stopped.
    }
    if (id != _listenId || _onEnd == null) return;
    await _listenClassic();
  }

  /// The recognizer's decibels as the 0 to 1 the port gives.
  static double _levelOf(double level) => ((level + 2) / 12).clamp(0.0, 1.0);

  void _onMicLevel(double level) {
    if (_onEnd == null) return;
    _onLevel?.call(_levelOf(level));
  }

  void _onResult(SpeechRecognitionResult r) => _hear(
    r.recognizedWords,
    r.confidence,
    isFinal: r.finalResult,
    segmentDone: r.resultType == ResultType.intermediate.value,
  );

  void _hear(
    String text,
    double confidence, {
    required bool isFinal,
    required bool segmentDone,
  }) {
    if (_onEnd == null) return;
    _began = true;
    _startTimer?.cancel();
    final before = _said.text;
    final words = _said.add(
      text,
      // A missing confidence is reported as -1; the port says 0.
      confidence: confidence > 0 ? confidence : 0,
      segmentDone: segmentDone,
    );
    if (isFinal) {
      if (_shouldWait()) {
        _linger();
      } else {
        _deliverFinal();
      }
      return;
    }
    // A blank result says nothing new.
    if (!words) return;
    // Words after the recognizer ended its turn: the person went on.
    if (_lingering) {
      _lingering = false;
      _stopRequested = false;
    }
    if (_said.text != before) _startQuiet();
    // A result after the recognizer said it stopped means it is still going:
    // the wait for a final starts over from this result.
    if (_finalGuard?.isActive ?? false) _waitForFinal();
    _onHeard?.call(_heard(isFinal: false));
  }

  /// The person said something new: the quiet that ends the turn starts over.
  void _startQuiet() {
    if (!_waitsForQuiet) return;
    _quiet?.cancel();
    _quiet = Timer(_tolerance, _quietEnough);
  }

  /// The final result arrived, and the person may not be done: the recognizer
  /// ended its turn on its own, before the quiet was as long as the tolerance,
  /// with words that are not a whole command, and there is time to wait.
  bool _shouldWait() =>
      _waitsForQuiet &&
      !_stopRequested &&
      !_isNearCap &&
      !_said.isEmpty &&
      (_quiet?.isActive ?? false) &&
      !(_actNow?.call(_said.text) ?? false);

  /// Keeps the listen open past the recognizer's end of turn: the caption keeps
  /// its words, and the recognizer listens again for what follows.
  void _linger() {
    _lingering = true;
    _finalGuard?.cancel();
    _onHeard?.call(_heard(isFinal: false));
    unawaited(_resume(_listenId));
  }

  /// Opens the recognizer again, the way the listen began, for the rest of the
  /// sentence. What it hears is joined to what was heard.
  Future<void> _resume(int id) async {
    bool gone() => id != _listenId || !_lingering || _onEnd == null;
    final mode = _mic;
    _refusals = 0;
    if (_inMic && mode != null) {
      _inMic = false;
      _micLive = false;
      try {
        await mode.mic.cancel();
      } on Object {
        // Already let go.
      }
    } else {
      try {
        await _stt.cancel();
      } on Object {
        // Already stopped.
      }
    }
    if (gone()) return;
    if (_wantCallMic()) {
      if (await _startCallMic(id)) return;
      if (gone()) return;
    }
    await _listenClassic();
  }

  /// The person has been quiet for the tolerance: the turn is over.
  void _quietEnough() {
    if (_onEnd == null) return;
    if (_lingering) {
      _deliverFinal();
      return;
    }
    _stopRequested = true;
    unawaited(stop());
  }

  /// The hard cap: the listen is over, with what was said.
  void _capReached() {
    if (_onEnd == null) return;
    if (_lingering) {
      _deliverFinal();
      return;
    }
    _stopRequested = true;
    unawaited(stop());
  }

  SpeechHeard _heard({required bool isFinal}) => SpeechHeard(
    _said.text,
    isFinal: isFinal,
    confidence: _said.confidence,
    segments: _said.segments,
  );

  void _onStatus(String status) {
    if (status == 'listening') {
      _began = true;
      _startTimer?.cancel();
      return;
    }
    if (status != 'done' && status != 'notListening') return;
    if (_onEnd == null) return;
    // The listen was opened again for more words: the end of the session
    // before it is not the end of the listen.
    if (_lingering) return;
    if (_said.isEmpty) {
      _end(SpeechEnd.nothingHeard);
      return;
    }
    // The recognizer owes a final result. If none comes, what was heard is
    // taken as final, so the loop never waits on a result that is lost.
    _waitForFinal();
  }

  void _waitForFinal() {
    _finalGuard?.cancel();
    _finalGuard = Timer(const Duration(milliseconds: 1800), _deliverFinal);
  }

  void _onError(SpeechRecognitionError e) => _fail(e.errorMsg);

  /// An error from the video call microphone's recognizer. Before any words,
  /// one that says the audio was refused sends the same listen to the old way,
  /// once; the phone is remembered as not taking it.
  void _onMicError(String error) {
    final mode = _mic;
    if (_onEnd == null) return;
    if (mode != null && _inMic && _said.isEmpty && callMicRejected(error)) {
      _micFailed = true;
      _inMic = false;
      _micLive = false;
      mode.log?.call(
        'tempo-mic: fallback=classic reason=rejected error=$error',
      );
      unawaited(_retryClassic(mode, _listenId));
      return;
    }
    _fail(error);
  }

  Future<void> _retryClassic(CallMicMode mode, int id) async {
    await mode.mic.cancel();
    if (id != _listenId || _onEnd == null) return;
    await _listenClassic();
  }

  void _fail(String error) {
    if (_onEnd == null) return;
    final quiet =
        error == 'error_no_match' ||
        error == 'error_speech_timeout' ||
        error == 'error_busy';
    // A listen that waits for more words has some to hand over, whatever
    // went wrong with the second session.
    if (quiet || (_lingering && !_said.isEmpty)) {
      // The recognizer gave up, not broke. Words it heard before are still what
      // was said.
      _deliverFinal();
    } else {
      _end(SpeechEnd.failed);
    }
  }

  /// Ends the listen with everything said, or with nothing heard.
  void _deliverFinal() {
    if (_onEnd == null) return;
    if (_said.isEmpty) {
      _end(SpeechEnd.nothingHeard);
      return;
    }
    final id = _listenId;
    _onHeard?.call(_heard(isFinal: true));
    // The listener may have cancelled or listened again from inside the call.
    if (id == _listenId) _end(SpeechEnd.finished);
  }

  void _end(SpeechEnd how) {
    final done = _onEnd;
    _onEnd = null;
    _finalGuard?.cancel();
    _startTimer?.cancel();
    _resetTurn();
    _letGoOfCallMic();
    done?.call(how);
  }

  /// However a listen ended, the video call microphone is not kept.
  void _letGoOfCallMic() {
    if (!_micLive) return;
    _micLive = false;
    _inMic = false;
    final mode = _mic;
    if (mode != null) unawaited(mode.mic.cancel());
  }

  @override
  Future<void> stop() async {
    final mode = _mic;
    try {
      if (_inMic && mode != null) {
        await mode.mic.stop();
      } else {
        await _stt.stop();
      }
    } on Object {
      // Already stopped.
    }
  }

  @override
  Future<void> cancel() async {
    _listenId++;
    _onEnd = null;
    _onHeard = null;
    _said.clear();
    _finalGuard?.cancel();
    _startTimer?.cancel();
    _resetTurn();
    final mode = _mic;
    if (_micLive && mode != null) {
      final wasInMic = _inMic;
      _micLive = false;
      _inMic = false;
      try {
        await mode.mic.cancel();
      } on Object {
        // Already let go.
      }
      if (wasInMic) return;
    }
    try {
      await _stt.cancel();
    } on Object {
      // Already stopped.
    }
  }
}

/// [SpeechClient] over the phone's own text to speech voices (`flutter_tts`).
class DeviceSpeechClient implements SpeechClient {
  DeviceSpeechClient([FlutterTts? tts]) : _tts = tts ?? FlutterTts();

  final FlutterTts _tts;
  Future<void>? _ready;

  Future<void> _prepare() => _ready ??= () async {
    // Wait for each sentence to be said, so the queue can move to the next.
    await _tts.awaitSpeakCompletion(true);
    await _tts.setVolume(1);
  }();

  @override
  Future<void> speak(String text) async {
    await _prepare();
    await _tts.speak(text);
  }

  @override
  Future<void> stop() async {
    try {
      await _tts.stop();
    } on Object {
      // Nothing was speaking.
    }
  }

  @override
  Future<List<SpeechVoice>> voices() async {
    try {
      final raw = await _tts.getVoices;
      if (raw is! List) return const [];
      final out = <SpeechVoice>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final name = item['name'];
        final locale = item['locale'];
        if (name is String && name.isNotEmpty && locale is String) {
          final quality = item['quality'];
          out.add(
            SpeechVoice(
              name: name,
              locale: locale,
              quality: quality is String && quality.isNotEmpty ? quality : null,
              networkRequired: switch (item['network_required']) {
                '1' || 1 || true => true,
                '0' || 0 || false => false,
                _ => null,
              },
            ),
          );
        }
      }
      out.sort((a, b) {
        final byLocale = a.locale.compareTo(b.locale);
        return byLocale != 0 ? byLocale : a.name.compareTo(b.name);
      });
      return out;
    } on Object {
      return const [];
    }
  }

  @override
  Future<void> useVoice(SpeechVoice? voice) async {
    try {
      if (voice == null) {
        await _tts.clearVoice();
      } else {
        await _tts.setVoice({'name': voice.name, 'locale': voice.locale});
      }
    } on Object {
      // The phone keeps its default voice.
    }
  }
}

/// [MicPermission] over `permission_handler`.
class PermissionHandlerMic implements MicPermission {
  const PermissionHandlerMic();

  MicStatus _map(PermissionStatus s) => s.isGranted
      ? MicStatus.granted
      : s.isPermanentlyDenied
      ? MicStatus.permanentlyDenied
      : MicStatus.denied;

  @override
  Future<MicStatus> status() async => _map(await Permission.microphone.status);

  @override
  Future<MicStatus> request() async =>
      _map(await Permission.microphone.request());

  @override
  Future<void> openSettings() async {
    await openAppSettings();
  }
}

/// What the audio session's [event] means for voice mode.
AudioFocusChange focusChangeFor(AudioInterruptionEvent event) {
  if (!event.begin) return AudioFocusChange.regained;
  return event.type == AudioInterruptionType.unknown
      ? AudioFocusChange.lostForGood
      : AudioFocusChange.lostForNow;
}

/// [VoiceAudio] over the audio session. It asks for transient focus while
/// voice mode is open, marks the audio as assistant audio, and reports when
/// the focus is taken and when it comes back. The reply is spoken by the
/// phone's own voice engine, whose audio attributes `flutter_tts` does not let
/// the app set.
class AudioSessionVoiceAudio implements VoiceAudio {
  final _focus = StreamController<AudioFocusChange>.broadcast();
  StreamSubscription<AudioInterruptionEvent>? _sub;

  @override
  Stream<AudioFocusChange> get focus => _focus.stream;

  @override
  Future<void> begin() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(
        const AudioSessionConfiguration(
          androidAudioAttributes: AndroidAudioAttributes(
            contentType: AndroidAudioContentType.speech,
            usage: AndroidAudioUsage.assistant,
          ),
          androidAudioFocusGainType: AndroidAudioFocusGainType.gainTransient,
        ),
      );
      await _sub?.cancel();
      _sub = session.interruptionEventStream.listen(
        (event) => _focus.add(focusChangeFor(event)),
      );
      await session.setActive(true);
    } on Object {
      // No audio session on this platform: voice mode still works.
    }
  }

  @override
  Future<void> end() async {
    await _sub?.cancel();
    _sub = null;
    try {
      final session = await AudioSession.instance;
      await session.setActive(false);
      // Back to what the music player expects.
      await session.configure(const AudioSessionConfiguration.music());
    } on Object {
      // Nothing to give back.
    }
  }
}
