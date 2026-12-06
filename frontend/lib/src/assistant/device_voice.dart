import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:tempo/src/assistant/speech.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

// The classes here are thin wrappers over the phone: the recognizer, the
// phone's own voices, the microphone permission and the audio session. They
// hold no logic worth a test; everything that decides something is behind the
// interfaces in voice_ports.dart and speech.dart and is tested there. How they
// behave on a real phone has to be checked on a phone.

/// [SpeechInput] over the phone's recognizer (`speech_to_text`). Audio goes to
/// the system recognizer, never to the Tempo server.
class SpeechToTextInput implements SpeechInput {
  SpeechToTextInput([SpeechToText? recognizer])
    : _stt = recognizer ?? SpeechToText();

  final SpeechToText _stt;
  bool _ready = false;
  void Function(SpeechHeard)? _onHeard;
  void Function(SpeechEnd)? _onEnd;
  String _lastText = '';
  double _lastConfidence = 0;
  bool _gotAny = false;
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
    _onHeard = onHeard;
    _onEnd = onEnd;
    _lastText = '';
    _lastConfidence = 0;
    _gotAny = false;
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
    _gotAny = true;
    _lastText = r.recognizedWords;
    // The plugin reports a missing confidence as -1; the port says 0.
    _lastConfidence = r.confidence > 0 ? r.confidence : 0;
    _onHeard?.call(
      SpeechHeard(
        r.recognizedWords,
        isFinal: r.finalResult,
        confidence: _lastConfidence,
      ),
    );
    if (r.finalResult) _end(SpeechEnd.finished);
  }

  void _onStatus(String status) {
    if (status != 'done' && status != 'notListening') return;
    if (_onEnd == null) return;
    if (!_gotAny) {
      _end(SpeechEnd.nothingHeard);
      return;
    }
    // The recognizer owes a final result. If none comes, the last partial
    // is taken as final, so the loop never waits on a result that is lost.
    _finalGuard?.cancel();
    _finalGuard = Timer(const Duration(milliseconds: 1800), () {
      if (_onEnd == null) return;
      _onHeard?.call(
        SpeechHeard(_lastText, isFinal: true, confidence: _lastConfidence),
      );
      _end(SpeechEnd.finished);
    });
  }

  void _onError(SpeechRecognitionError e) {
    final quiet =
        e.errorMsg == 'error_no_match' ||
        e.errorMsg == 'error_speech_timeout' ||
        e.errorMsg == 'error_busy';
    _end(quiet && !_gotAny ? SpeechEnd.nothingHeard : SpeechEnd.failed);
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
    _onEnd = null;
    _onHeard = null;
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
