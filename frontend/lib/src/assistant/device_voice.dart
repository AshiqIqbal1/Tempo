import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';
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
class SpeechToTextInput implements SpeechInput {
  SpeechToTextInput([SpeechToText? recognizer])
    : _stt = recognizer ?? SpeechToText();

  final SpeechToText _stt;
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
  }) async {
    _listenId++;
    _onHeard = onHeard;
    _onEnd = onEnd;
    _said.clear();
    _finalGuard?.cancel();
    try {
      await _stt.listen(
        onResult: _onResult,
        onSoundLevelChange: onLevel == null
            ? null
            : (level) => onLevel(((level + 2) / 12).clamp(0.0, 1.0)),
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          listenMode: ListenMode.dictation,
          listenFor: const Duration(seconds: 30),
          pauseFor: const Duration(seconds: 2),
        ),
      );
    } on Object {
      _end(SpeechEnd.failed);
    }
  }

  void _onResult(SpeechRecognitionResult r) {
    if (_onEnd == null) return;
    final words = _said.add(
      r.recognizedWords,
      // The plugin reports a missing confidence as -1; the port says 0.
      confidence: r.confidence > 0 ? r.confidence : 0,
      segmentDone: r.resultType == ResultType.intermediate.value,
    );
    if (r.finalResult) {
      _deliverFinal();
      return;
    }
    // A blank result says nothing new.
    if (!words) return;
    // A result after the recognizer said it stopped means it is still going:
    // the wait for a final starts over from this result.
    if (_finalGuard?.isActive ?? false) _waitForFinal();
    _onHeard?.call(_heard(isFinal: false));
  }

  SpeechHeard _heard({required bool isFinal}) => SpeechHeard(
    _said.text,
    isFinal: isFinal,
    confidence: _said.confidence,
    segments: _said.segments,
  );

  void _onStatus(String status) {
    if (status != 'done' && status != 'notListening') return;
    if (_onEnd == null) return;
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

  void _onError(SpeechRecognitionError e) {
    if (_onEnd == null) return;
    final quiet =
        e.errorMsg == 'error_no_match' ||
        e.errorMsg == 'error_speech_timeout' ||
        e.errorMsg == 'error_busy';
    if (quiet) {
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
    done?.call(how);
  }

  @override
  Future<void> stop() async {
    try {
      await _stt.stop();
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
