import 'dart:async';

import 'package:tempo/src/assistant/speech.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

import 'fake_wake.dart';

/// A voice the test finishes by hand, or that finishes by itself.
class FakeSpeechClient implements SpeechClient {
  final List<String> spoken = [];
  final List<Completer<void>> _open = [];
  int stops = 0;
  bool failNext = false;
  int overlap = 0;
  int maxOverlap = 0;

  /// Every sentence ends as soon as it starts.
  bool autoFinish = false;

  /// The phone's speech engine asks for the audio focus itself when it starts
  /// to speak (it is not the app's own session) and gives it back when it is
  /// done or stopped. When set, that is played on this audio.
  FakeVoiceAudio? focusAudio;
  bool _holdingFocus = false;

  void _takeFocus() {
    final audio = focusAudio;
    if (audio == null || _holdingFocus) return;
    _holdingFocus = true;
    // The real request arrives a moment after the speak call.
    Timer.run(audio.takeAudio);
  }

  void _giveFocusBack() {
    final audio = focusAudio;
    if (audio == null || !_holdingFocus) return;
    _holdingFocus = false;
    Timer.run(audio.giveAudioBack);
  }

  List<SpeechVoice> available = const [];
  SpeechVoice? chosen;

  @override
  Future<void> speak(String text) {
    spoken.add(text);
    _takeFocus();
    if (failNext) {
      failNext = false;
      _giveFocusBack();
      return Future.error(StateError('no voice'));
    }
    if (autoFinish) {
      return Future<void>.delayed(Duration.zero).whenComplete(_giveFocusBack);
    }
    overlap++;
    if (overlap > maxOverlap) maxOverlap = overlap;
    final c = Completer<void>();
    _open.add(c);
    return c.future.whenComplete(() {
      overlap--;
      _giveFocusBack();
    });
  }

  /// The sentence being spoken ends by itself.
  void finish() => _open.removeAt(0).complete();

  bool get speaking => _open.isNotEmpty;

  @override
  Future<void> stop() async {
    stops++;
    for (final c in _open) {
      if (!c.isCompleted) c.complete();
    }
    _open.clear();
  }

  @override
  Future<List<SpeechVoice>> voices() async => available;

  int useVoiceCalls = 0;

  @override
  Future<void> useVoice(SpeechVoice? voice) async {
    useVoiceCalls++;
    chosen = voice;
  }
}

/// A recognizer the test speaks into.
class FakeSpeechInput implements SpeechInput {
  bool canInitialize = true;
  int initializes = 0;
  int listens = 0;
  int cancels = 0;
  int stops = 0;

  /// What the last listen was asked for.
  Duration pauseTolerance = Duration.zero;
  bool Function(String words)? actNow;

  void Function(SpeechHeard)? _onHeard;
  void Function(SpeechEnd)? _onEnd;
  void Function(double)? _onLevel;

  bool get listening => _onHeard != null && _active;
  bool _active = false;

  /// When set, says when the recognizer takes and lets go of the microphone.
  MicLog? mic;

  /// What the phone's recognizer does with the audio focus: it asks for it
  /// when a listen starts, keeps it for the whole listen, and gives it back
  /// when the listen ends, however it ends (the app cancels it, it finishes,
  /// or it fails). Seen in the log of a Samsung A15 on Android 16.
  void holdFocusWhileListening(FakeVoiceAudio audio) {
    _audio = audio;
  }

  FakeVoiceAudio? _audio;
  bool _holdingFocus = false;

  void _takeFocus() {
    final audio = _audio;
    if (audio == null || _holdingFocus) return;
    _holdingFocus = true;
    // The real request arrives a moment after the listen call.
    Timer.run(audio.takeAudio);
  }

  void _giveFocusBack() {
    final audio = _audio;
    if (audio == null || !_holdingFocus) return;
    _holdingFocus = false;
    Timer.run(audio.giveAudioBack);
  }

  @override
  Future<bool> initialize() async {
    initializes++;
    return canInitialize;
  }

  @override
  Future<void> listen({
    required void Function(SpeechHeard heard) onHeard,
    required void Function(SpeechEnd end) onEnd,
    void Function(double level)? onLevel,
    Duration pauseTolerance = Duration.zero,
    bool Function(String words)? actNow,
  }) async {
    listens++;
    this.pauseTolerance = pauseTolerance;
    this.actNow = actNow;
    _active = true;
    mic?.inputStart();
    _takeFocus();
    _onHeard = onHeard;
    _onEnd = onEnd;
    _onLevel = onLevel;
  }

  @override
  Future<void> stop() async {
    stops++;
    _active = false;
    mic?.inputEnd();
    _giveFocusBack();
  }

  @override
  Future<void> cancel() async {
    cancels++;
    _active = false;
    mic?.inputEnd();
    _giveFocusBack();
  }

  // The callbacks are kept after a cancel on purpose: a real recognizer can
  // still deliver a result that was on its way, and the controller must drop
  // it.

  void partial(String text) => _onHeard?.call(SpeechHeard(text));

  void level(double value) => _onLevel?.call(value);

  /// The person says [text] and the recognizer finishes.
  void say(String text, {double confidence = 0.9}) {
    _onHeard?.call(SpeechHeard(text, isFinal: true, confidence: confidence));
    _onEnd?.call(SpeechEnd.finished);
    mic?.inputEnd();
    _giveFocusBack();
  }

  void heardNothing() {
    _onEnd?.call(SpeechEnd.nothingHeard);
    mic?.inputEnd();
    _giveFocusBack();
  }

  void fail() {
    _onEnd?.call(SpeechEnd.failed);
    mic?.inputEnd();
    _giveFocusBack();
  }
}

class FakeMic implements MicPermission {
  FakeMic(this.current);

  MicStatus current;

  /// What a prompt turns the status into.
  MicStatus answer = MicStatus.granted;
  int requests = 0;
  int statusChecks = 0;
  int settingsOpened = 0;

  @override
  Future<MicStatus> status() async {
    statusChecks++;
    return current;
  }

  @override
  Future<MicStatus> request() async {
    requests++;
    if (current == MicStatus.permanentlyDenied) return current;
    current = answer;
    return current;
  }

  @override
  Future<void> openSettings() async => settingsOpened++;
}

class FakeVoiceAudio implements VoiceAudio {
  int begins = 0;
  int ends = 0;
  final _focus = StreamController<AudioFocusChange>.broadcast();

  @override
  Future<void> begin() async => begins++;

  @override
  Future<void> end() async => ends++;

  @override
  Stream<AudioFocusChange> get focus => _focus.stream;

  /// Something takes the focus and will give it back: a call, or the phone's
  /// own recognizer.
  void takeAudio() => _focus.add(AudioFocusChange.lostForNow);

  /// Something takes the focus and keeps it, such as another app that starts
  /// playing.
  void takeAudioForGood() => _focus.add(AudioFocusChange.lostForGood);

  /// Whoever took the focus gives it back.
  void giveAudioBack() => _focus.add(AudioFocusChange.regained);
}
