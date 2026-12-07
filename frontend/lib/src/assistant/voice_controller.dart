import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/call_mic.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/device_voice.dart';
import 'package:tempo/src/assistant/local_commands.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/playback.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/speech.dart';
import 'package:tempo/src/assistant/spoken_answer.dart';
import 'package:tempo/src/assistant/voice_ports.dart';
import 'package:tempo/src/assistant/wake_word.dart';
import 'package:tempo/src/assistant/wake_word_android.dart';
import 'package:tempo/src/calls/call_phrase.dart';
import 'package:tempo/src/calls/call_prompt.dart';
import 'package:tempo/src/calls/call_voice.dart';
import 'package:tempo/src/models/track.dart';

/// The one speech recognizer layer: voice mode, the Search microphone and the
/// Ask chat microphone all listen through it. On Android it listens through the
/// video call microphone while the Settings switch is on (call_mic.dart), read
/// at every listen. The log line it prints says which mode a listen used and
/// carries no words.
final speechInputProvider = Provider<SpeechInput>(
  (ref) => SpeechToTextInput(
    null,
    appCallMicMode(
      enabled: () => ref.read(assistantSettingsProvider).videoCallMic,
    ),
  ),
);

final speechClientProvider = Provider<SpeechClient>(
  (ref) => DeviceSpeechClient(),
);

/// The voices the phone offers, best first, for the Voice setting.
final deviceVoicesProvider = FutureProvider.autoDispose<List<SpeechVoice>>(
  (ref) => ref.read(speechClientProvider).voices(),
);

final micPermissionProvider = Provider<MicPermission>(
  (ref) => const PermissionHandlerMic(),
);

final voiceAudioProvider = Provider<VoiceAudio>(
  (ref) => AudioSessionVoiceAudio(),
);

/// The wake word detector. Only Android has one: elsewhere voice mode listens
/// hands free, as it did before there was a wake word.
final wakeWordProvider = Provider<WakeWordDetector>(
  (ref) => Platform.isAndroid ? SherpaWakeWord() : const UnsupportedWakeWord(),
);

/// What tells the person the wake word was heard.
final wakeCueProvider = Provider<WakeCue>((ref) => const HapticWakeCue());

/// Whether the line that says the wake word is not working has been shown
/// during this run of the app. It is said once, not each time voice mode
/// opens.
final wakeNoticeShownProvider = StateProvider<bool>((ref) => false);

/// The waits of voice mode.
class VoiceTimings {
  const VoiceTimings({
    this.recognizerGrab = const Duration(milliseconds: 1500),
    this.focusReturn = const Duration(milliseconds: 2500),
    this.confirmWait = const Duration(seconds: 8),
    this.quickEnd = const Duration(seconds: 1),
    this.retry = const Duration(milliseconds: 400),
    this.retryCap = const Duration(seconds: 5),
    this.duckRelease = const Duration(milliseconds: 1500),
    this.wakeCooldown = const Duration(seconds: 2),
    this.pauseTolerance = const Duration(milliseconds: 1800),
  });

  /// How long after a listen starts a loss of the audio is taken to be the
  /// phone's recognizer asking for it. The recognizer asked 40 to 125 ms after
  /// the listen started on the phone this was measured on.
  final Duration recognizerGrab;

  /// How long the audio may take to come back after the recognizer is done
  /// before it is taken that another app has it. The recognizer's own session
  /// was seen to keep the audio for 2 s from its start, so this outlasts that
  /// even for a listen that ended right away.
  final Duration focusReturn;

  /// How long a sentence the recognizer was unsure of waits for a yes before
  /// it is dropped and the orb listens again.
  final Duration confirmWait;

  /// A listen that ends sooner than this after it began has failed to listen,
  /// rather than listened to a silence.
  final Duration quickEnd;

  /// How long to wait before listening again after a listen that ended
  /// sooner than [quickEnd]. A listen that keeps ending that soon waits twice
  /// as long each time, up to [retryCap].
  final Duration retry;
  final Duration retryCap;

  /// How long the music stays lowered after the last words heard, when no
  /// sentence follows them.
  final Duration duckRelease;

  /// How long a "hey Tempo" is ignored after the orb goes back to waiting: the
  /// tail of the last answer, or the music, must not wake it again.
  final Duration wakeCooldown;

  /// How long the person may be quiet in the middle of a request before it is
  /// taken to be finished. The phone's recognizer ends its turn after about a
  /// second, which cut a sentence off at a pause between its words.
  final Duration pauseTolerance;
}

final voiceTimingsProvider = Provider<VoiceTimings>(
  (ref) => const VoiceTimings(),
);

/// Whether the microphone prompt has been shown and refused during this run
/// of the app. It is not asked again until the app restarts: the person's
/// "no" is not a question to repeat each time voice mode opens.
final micPromptRefusedProvider = StateProvider<bool>((ref) => false);

/// What kind of question about a call voice mode is asking.
enum VoiceCallAsk { confirm, choose, explain, off, who }

/// A question about a call, as voice mode shows and says it. It holds a name
/// and a number on screen: it lives in memory only.
class VoiceCall {
  const VoiceCall({required this.ask, required this.words});

  final VoiceCallAsk ask;
  final CallWords words;

  // Not the words: a stray print of this must not write a name down.
  @override
  String toString() => 'VoiceCall($ask)';
}

class VoiceState {
  const VoiceState({
    this.orb = OrbState.initial,
    this.opening = true,
    this.heard = '',
    this.reply = '',
    this.spoken = '',
    this.pending,
    this.step,
    this.tool,
    this.upFirst,
    this.failure,
    this.level = 0,
    this.canOpenSettings = false,
    this.noRecognizer = false,
    this.call,
    this.handedOff = false,
    this.wakeFailed = false,
    this.wakeNotice = false,
  });

  final OrbState orb;

  /// Voice mode has just opened and does not know yet whether it can listen.
  /// It is drawn as listening, as the board opens, and drops to the mic off
  /// look if it cannot.
  final bool opening;

  /// What the person said, live while they speak.
  final String heard;

  /// What the assistant answered, as it arrives, or what was done.
  final String reply;

  /// The part of [reply] that has begun to be spoken, so the caption follows
  /// the voice and does not run ahead of it.
  final String spoken;

  /// A heard sentence waiting for a spoken yes or no.
  final String? pending;

  /// The step the assistant is on ("Searching your library") and the tool
  /// behind it, while it thinks.
  final String? step;
  final String? tool;

  /// The song that started, for the Up first row.
  final TrackModel? upFirst;

  /// Why the last turn failed.
  final ChatError? failure;

  /// The microphone level, 0 to 1.
  final double level;

  /// The microphone is off and the phone's settings can turn it on.
  final bool canOpenSettings;

  /// The phone has no speech recognition to listen with.
  final bool noRecognizer;

  /// The question about a call that waits for a spoken answer, or the line
  /// that says Contacts is off.
  final VoiceCall? call;

  /// A call was confirmed and the phone app is opening. Voice mode has let go
  /// of the microphone and the audio and the page closes.
  final bool handedOff;

  /// The wake word detector could not be used: the orb listens when it is
  /// tapped instead.
  final bool wakeFailed;

  /// The line that says so is shown now (once per run of the app).
  final bool wakeNotice;

  VoiceState copyWith({
    OrbState? orb,
    bool? opening,
    String? heard,
    String? reply,
    String? spoken,
    String? pending,
    bool clearPending = false,
    String? step,
    String? tool,
    bool clearStep = false,
    TrackModel? upFirst,
    bool clearUpFirst = false,
    ChatError? failure,
    bool clearFailure = false,
    double? level,
    bool? canOpenSettings,
    bool? noRecognizer,
    VoiceCall? call,
    bool clearCall = false,
    bool? handedOff,
    bool? wakeFailed,
    bool? wakeNotice,
  }) => VoiceState(
    orb: orb ?? this.orb,
    opening: opening ?? this.opening,
    heard: heard ?? this.heard,
    reply: reply ?? this.reply,
    spoken: spoken ?? this.spoken,
    pending: clearPending ? null : pending ?? this.pending,
    step: clearStep ? null : step ?? this.step,
    tool: clearStep ? null : tool ?? this.tool,
    upFirst: clearUpFirst ? null : upFirst ?? this.upFirst,
    failure: clearFailure ? null : failure ?? this.failure,
    level: level ?? this.level,
    canOpenSettings: canOpenSettings ?? this.canOpenSettings,
    noRecognizer: noRecognizer ?? this.noRecognizer,
    call: clearCall ? null : call ?? this.call,
    handedOff: handedOff ?? this.handedOff,
    wakeFailed: wakeFailed ?? this.wakeFailed,
    wakeNotice: wakeNotice ?? this.wakeNotice,
  );
}

final voiceControllerProvider =
    NotifierProvider.autoDispose<VoiceController, VoiceState>(
      VoiceController.new,
    );

/// Voice mode: listens, sends what was heard, and listens again, hands free.
///
/// On a phone with a wake word detector it waits for "hey Tempo" instead: the
/// detector has the microphone, the music plays on, and the recognizer, which
/// would hear the lyrics, listens only for one command after the wake word or
/// a tap, and then the detector takes the microphone back. The two never hold
/// it together.
///
/// Without a detector it listens until the page is left. Silence never stops
/// it: when the phone's recognizer gives up on a quiet stretch it is asked
/// again. What was said
/// runs as it would in the chat, music keeps playing, and the only thing said
/// aloud is "Playing" and the title of a song that starts.
///
/// The orb's state comes from [reduceOrb]. Everything that takes time is
/// guarded by a counter, so a result, a sentence or a reply that arrives after
/// the person talked over it, or after leaving, is dropped.
class VoiceController extends AutoDisposeNotifier<VoiceState> {
  late SpeechQueue _queue;
  late SpeechClient _speech;
  Timer? _confirm;
  Timer? _relisten;
  Timer? _focusReturn;
  Timer? _duckRelease;
  StreamSubscription<AudioFocusChange>? _focusSub;
  int _listenId = 0;
  int _turnId = 0;
  bool _started = false;
  bool _audioOpen = false;
  bool _left = false;
  bool _disposed = false;

  // A question about a call waits for a spoken answer. [_callWait] ends it
  // when nobody answers, [_callGen] tells a timer or a listen that its
  // question is over, and [_callMisses] counts the answers that were not
  // clear.
  Timer? _callWait;
  int _callGen = 0;
  int _callMisses = 0;

  // A call was handed to the dialer: voice mode never gives the music back,
  // and leaving does not stop the call turn that is opening the dialer.
  bool _keepPaused = false;
  DateTime _listenStarted = DateTime.fromMillisecondsSinceEpoch(0);

  // Listens in a row that ended at once, for how long to wait before the next.
  int _quickEnds = 0;

  // The audio focus voice mode holds, as the audio session reported it. The
  // phone's recognizer takes the focus for itself while it listens, which the
  // session reports as a loss. [_grabUntil] ends the moment after a listen
  // starts in which a loss is put down to the recognizer, and [_grabbed] says
  // one was.
  bool _focusHeld = true;
  bool _grabbed = false;
  DateTime? _grabUntil;

  // The phone's speech engine asks for the audio the same way when it starts to
  // say a line, and gives it back when the line is done. [_speechUntil] ends
  // the moment after a line begins in which a loss is put down to it.
  DateTime? _speechUntil;

  // A listen that waits for the recognizer to give the audio back. The
  // recognizer takes one session at a time: asked again while the last one
  // still holds the audio, it turns the listen away, and its audio request
  // lands outside the window of the listen that caused it.
  void Function()? _afterRelease;

  // The music is lowered while the person speaks and while the voice says
  // what it started. [_duckBase] is the volume it had, and [_duckedTo] what it
  // was lowered to, so a volume that someone else set meanwhile is left
  // alone. Changes to the volume run one after another in [_volume].
  double? _duckBase;
  double? _duckedTo;
  Future<void> _volume = Future.value();

  /// The share of its volume the music keeps while someone is speaking.
  static const duckShare = 0.25;

  // The wake word. [_wakeMode] is set when the phone has a detector, and holds
  // for the whole visit, even if the detector then fails and the orb is left to
  // taps. [_wakeReady] says the model loaded. [_micWithDetector] is true from
  // before the detector is asked for the microphone until it has let go, so a
  // recognizer is never started in between. Starting and stopping the detector
  // run one after another in [_wakeOps].
  bool _wakeMode = false;
  bool _wakeReady = false;
  bool _micWithDetector = false;
  bool _lostForGood = false;
  bool _cooldownPending = false;
  DateTime _wakeBlockedUntil = DateTime.fromMillisecondsSinceEpoch(0);
  StreamSubscription<void>? _wakeSub;
  Future<void> _wakeOps = Future.value();

  // Taken once, in build: leaving runs while the provider is being disposed,
  // and a provider cannot be read after that.
  late WakeWordDetector _detector;
  late WakeCue _cue;
  late SpeechInput _input;
  late VoiceAudio _audio;
  late ChatController _chat;
  late VoiceTimings _timings;
  late MicPermission _mic;
  late PlaybackPort _player;

  @override
  VoiceState build() {
    // An invalidated provider builds again on this same object, so nothing
    // from the last run may be left over.
    _confirm?.cancel();
    _relisten?.cancel();
    _focusReturn?.cancel();
    _duckRelease?.cancel();
    _callWait?.cancel();
    _callGen = 0;
    _callMisses = 0;
    _keepPaused = false;
    _focusSub = null;
    _focusHeld = true;
    _grabbed = false;
    _grabUntil = null;
    _speechUntil = null;
    _afterRelease = null;
    _listenId = 0;
    _turnId = 0;
    _quickEnds = 0;
    _started = false;
    _audioOpen = false;
    _left = false;
    _disposed = false;
    _duckBase = null;
    _duckedTo = null;
    _volume = Future.value();
    _wakeSub = null;
    _wakeMode = false;
    _wakeReady = false;
    _micWithDetector = false;
    _lostForGood = false;
    _cooldownPending = false;
    _wakeBlockedUntil = DateTime.fromMillisecondsSinceEpoch(0);
    _wakeOps = Future.value();
    _detector = ref.read(wakeWordProvider);
    _cue = ref.read(wakeCueProvider);
    _input = ref.read(speechInputProvider);
    _audio = ref.read(voiceAudioProvider);
    _chat = ref.read(chatControllerProvider.notifier);
    _timings = ref.read(voiceTimingsProvider);
    _mic = ref.read(micPermissionProvider);
    _player = ref.read(playbackPortProvider);
    _speech = ref.read(speechClientProvider);
    _queue = SpeechQueue(
      _speech,
      onStarted: () => _orb(OrbEvent.speechStarted),
      onSentence: _onSentence,
    );
    ref.onDispose(() {
      _disposed = true;
      unawaited(leave());
    });
    return const VoiceState();
  }

  void _set(VoiceState next) {
    if (!_disposed) state = next;
  }

  void _orb(OrbEvent event) {
    if (_disposed) return;
    final next = reduceOrb(state.orb, event);
    if (next != state.orb) {
      state = state.copyWith(orb: next);
      // The detector has the microphone exactly while the orb waits.
      if (_wakeMode) unawaited(_syncWake());
    }
  }

  /// The caption follows the voice: each sentence joins it as it is said.
  void _onSentence(String sentence) {
    if (_disposed) return;
    _speechUntil = DateTime.now().add(_timings.recognizerGrab);
    final soFar = state.spoken;
    _set(state.copyWith(spoken: soFar.isEmpty ? sentence : '$soFar $sentence'));
  }

  // ---- opening ----

  /// Opens voice mode: checks the microphone and starts listening. Music that
  /// is playing keeps playing.
  Future<void> start() async {
    if (_started || _left) return;
    _started = true;
    // A question about a call that was asked in the chat was never heard here:
    // a yes in voice mode must not answer it.
    _dropHeldCall();
    await _applyVoice();
    var status = await _mic.status();
    if (status == MicStatus.denied && !ref.read(micPromptRefusedProvider)) {
      status = await _mic.request();
      if (_disposed) return;
      if (status != MicStatus.granted) {
        ref.read(micPromptRefusedProvider.notifier).state = true;
      }
    }
    if (_left) return;
    if (status != MicStatus.granted) {
      _micOff();
      return;
    }
    await _begin();
  }

  /// Gives the speech engine the voice chosen in Settings, or the phone's own.
  Future<void> _applyVoice() async {
    final settings = ref.read(assistantSettingsProvider);
    final name = settings.voiceName;
    final locale = settings.voiceLocale;
    try {
      await _speech.useVoice(
        name == null || locale == null
            ? null
            : SpeechVoice(name: name, locale: locale),
      );
    } on Object {
      // The phone keeps the voice it had.
    }
  }

  void _micOff() {
    _orb(OrbEvent.micDenied);
    _set(state.copyWith(opening: false, canOpenSettings: true));
  }

  Future<void> _begin() async {
    _audioOpen = true;
    await _audio.begin();
    _focusHeld = true;
    _grabbed = false;
    _focusSub ??= _audio.focus.listen(_onFocus);
    if (_left) return;
    final ready = await _input.initialize();
    if (_left) return;
    if (!ready) {
      _orb(OrbEvent.micDenied);
      _set(state.copyWith(opening: false, noRecognizer: true));
      return;
    }
    _set(
      state.copyWith(
        opening: false,
        canOpenSettings: false,
        noRecognizer: false,
      ),
    );
    if (await _startWake()) return;
    if (_left) return;
    _orb(OrbEvent.opened);
    _listen();
  }

  // ---- the wake word ----

  /// Loads the detector and waits for "hey Tempo". False when the phone has no
  /// detector, and voice mode listens hands free.
  Future<bool> _startWake() async {
    if (!_detector.supported) return false;
    _wakeMode = true;
    var ready = _wakeReady;
    if (!ready) {
      try {
        ready = await _detector.load();
      } on Object {
        ready = false;
      }
      if (_left || _disposed) return true;
    }
    if (!ready) {
      // The orb waits for a tap, says so once, and does not try again.
      _wakeFailed();
      _arriveWaiting();
      return true;
    }
    _wakeReady = true;
    _wakeSub ??= _detector.detections.listen(
      (_) => _onWakeHeard(),
      onError: (Object _) => _wakeBroke(),
    );
    _arriveWaiting();
    return true;
  }

  /// Voice mode has opened, or a microphone that was off is on: it waits.
  void _arriveWaiting() {
    _orb(OrbEvent.opened);
    _orb(OrbEvent.waiting);
  }

  /// Whether the detector should have the microphone now: the orb waits, or
  /// shows a failed turn, which "hey Tempo" can try again.
  bool get _wantDetector {
    if (!_wakeMode || !_wakeReady || state.wakeFailed) return false;
    if (_left || _disposed) return false;
    final orb = state.orb;
    return orb.phase == OrbPhase.paused &&
        (orb.reason == PauseReason.waiting || orb.reason == PauseReason.error);
  }

  /// Gives the detector the microphone, or takes it back, to match the orb.
  Future<void> _syncWake() => _wakeOps = _wakeOps.then((_) => _applyWake());

  Future<void> _applyWake() async {
    final want = _wantDetector;
    if (want && !_micWithDetector) {
      _micWithDetector = true;
      try {
        await _detector.start();
      } on Object {
        _micWithDetector = false;
        _wakeFailed();
        return;
      }
      if (_cooldownPending) {
        _cooldownPending = false;
        _wakeBlockedUntil = DateTime.now().add(_timings.wakeCooldown);
      }
    } else if (!want && _micWithDetector) {
      await _stopWake();
    }
  }

  /// The detector lets go of the microphone. Complete only when it has.
  Future<void> _stopWake() async {
    try {
      await _detector.stop();
    } on Object {
      // Nothing more can be done for a microphone that will not let go.
    } finally {
      _micWithDetector = false;
    }
  }

  /// Makes sure the detector does not have the microphone, whatever the orb
  /// says, before something else listens.
  Future<void> _releaseWake() => _wakeOps = _wakeOps.then((_) async {
    if (_micWithDetector) await _stopWake();
  });

  void _onWakeHeard() {
    if (!_micWithDetector || !_wantDetector) return;
    if (DateTime.now().isBefore(_wakeBlockedUntil)) return;
    unawaited(_woke());
  }

  /// "Hey Tempo": the cue, the music steps back, and the recognizer listens
  /// for the command once the detector has let go of the microphone.
  Future<void> _woke() async {
    final from = state.orb;
    _orb(OrbEvent.woke);
    if (state.orb == from) return;
    unawaited(_cue.play());
    _set(
      state.copyWith(
        clearPending: true,
        clearFailure: true,
        reply: '',
        spoken: '',
        clearUpFirst: true,
      ),
    );
    unawaited(_duck());
    _listen();
  }

  /// The detector cannot be used: the orb listens when it is tapped. Said
  /// once per run of the app, never an error, never a crash.
  void _wakeFailed() {
    if (_disposed || state.wakeFailed) return;
    final shown = ref.read(wakeNoticeShownProvider);
    if (!shown) ref.read(wakeNoticeShownProvider.notifier).state = true;
    _set(state.copyWith(wakeFailed: true, wakeNotice: !shown));
    unawaited(_releaseWake());
  }

  void _wakeBroke() => _wakeFailed();

  /// A command is over (or nothing was said): the recognizer lets go and the
  /// detector takes the microphone back, after a short cooldown so that the
  /// tail of the answer or the music cannot wake it at once.
  Future<void> _toWaiting() async {
    if (_left || _disposed) return;
    _confirm?.cancel();
    _relisten?.cancel();
    _endListen();
    final id = _listenId;
    await _input.cancel();
    // A tap, a call or leaving began something else meanwhile.
    if (id != _listenId || _left || _disposed) return;
    // A turn that began meanwhile is not interrupted.
    if (state.orb.phase == OrbPhase.thinking ||
        state.orb.phase == OrbPhase.speaking) {
      return;
    }
    _cooldownPending = true;
    _set(state.copyWith(level: 0, heard: '', clearPending: true));
    _orb(OrbEvent.waiting);
  }

  /// What comes after a turn: the orb listens again, or waits for "hey Tempo".
  void _afterTurn() {
    if (state.orb.phase != OrbPhase.listening) return;
    if (_wakeMode) {
      unawaited(_toWaiting());
    } else {
      _listen();
    }
  }

  // ---- listening ----

  /// Starts a listen. Nothing ends it but the person leaving: a recognizer
  /// that gives up is asked again by [_nothingUnderstood].
  void _listen() {
    if (_left || _disposed) return;
    if (_micWithDetector) {
      // The detector lets go of the microphone first, and only then does the
      // recognizer ask for it.
      unawaited(_releaseWake().then((_) => _listen()));
      return;
    }
    final turn = _turnId;
    if (_waitForRelease(() {
      if (turn == _turnId && state.orb.phase == OrbPhase.listening) _listen();
    })) {
      return;
    }
    final id = ++_listenId;
    _listenStarted = DateTime.now();
    _grabUntil = _listenStarted.add(_timings.recognizerGrab);
    _relisten?.cancel();
    _set(state.copyWith(heard: '', level: 0, clearPending: true));
    unawaited(
      _input
          .listen(
            onHeard: (heard) {
              if (id == _listenId) _onHeard(heard);
            },
            onEnd: (end) {
              if (id == _listenId) _onEnd(end);
            },
            onLevel: (level) {
              if (id == _listenId) _set(state.copyWith(level: level));
            },
            // A pause in the middle of a request does not end it, but a
            // whole command like "next" is not held back for one.
            pauseTolerance: _timings.pauseTolerance,
            actNow: (words) => matchLocalCommand(words) != null,
          )
          .whenComplete(() => _recognizerStarted(id)),
    );
  }

  /// The recognizer has started: its request for the audio comes now, which
  /// on a slow start is later than the window that began with the listen.
  void _recognizerStarted(int id) {
    if (id != _listenId) return;
    final until = DateTime.now().add(_timings.recognizerGrab);
    final was = _grabUntil;
    if (was == null || until.isAfter(was)) _grabUntil = until;
  }

  /// Holds [start] back while the recognizer's last session has not given the
  /// audio back, and runs it when it does. Never listen on top of a session
  /// that is still open. If the audio does not come back, another app has it,
  /// and the wait for that is [_endListen]'s. Returns whether [start] waits.
  bool _waitForRelease(void Function() start) {
    if (!_grabbed || _focusHeld) return false;
    _afterRelease = start;
    if (!(_focusReturn?.isActive ?? false)) _startFocusReturn();
    return true;
  }

  void _onHeard(SpeechHeard heard) {
    final words = heard.text.trim().isNotEmpty;
    if (words) _quickEnds = 0;
    // The music steps back while the person talks. A recognizer cannot tell a
    // song from a voice, and the person cannot talk over a loud one.
    if (words && !heard.isFinal) _ownerSpeaks();
    _set(
      state.copyWith(
        heard: heard.text,
        // The last turn's words give way to the new ones.
        reply: words ? '' : null,
        spoken: words ? '' : null,
        clearUpFirst: words,
        clearFailure: words,
      ),
    );
    if (!heard.isFinal) return;
    _endListen();
    _handle(_wordsToAct(heard), heard.confidence);
  }

  /// The words to act on: what was heard, except that a call sentence is read
  /// from the piece of speech it starts in. A recognizer that changes its mind
  /// about the first word ("cool", then "call mum") leaves "cool call mum",
  /// which does not start like a call and would go to the server. A piece that
  /// starts a call is the sentence, whatever came before it; any other
  /// sentence is left as it was heard.
  String _wordsToAct(SpeechHeard heard) {
    final text = heard.text.trim();
    if (readCallPhrase(text) != null) return text;
    final pieces = heard.segments;
    for (var from = pieces.length - 1; from >= 1; from--) {
      final call = pieces.sublist(from).join(' ').trim();
      if (readCallPhrase(call) != null) return call;
    }
    return text;
  }

  void _handle(String text, double confidence) {
    if (text.isEmpty) {
      unawaited(_unduck());
      _nothingHeard();
    } else if (isUnsure(confidence) &&
        !_isCallText(text) &&
        !_chat.asksWhichSong) {
      unawaited(_unduck());
      _askConfirm(text);
    } else {
      // A call sentence the recognizer was unsure of is asked once, by the
      // call question, which says what was heard.
      unawaited(_submit(text, unsure: isUnsure(confidence)));
    }
  }

  /// A call is being arranged, or [text] begins one. Either way the words are
  /// handled on the phone.
  bool _isCallText(String text) => _callHeld || readCallPhrase(text) != null;

  void _onEnd(SpeechEnd end) {
    _endListen();
    // The end the app hears of is not always the end of the recognizer's
    // session, which can hold the audio for a while after. Telling it to let
    // go ends it now.
    unawaited(_input.cancel());
    unawaited(_unduck());
    // With a wake word, a quiet listen is a command that was not given: the
    // orb waits again. A recognizer that failed is asked once more first.
    if (_wakeMode && end != SpeechEnd.failed) {
      unawaited(_toWaiting());
      return;
    }
    _nothingUnderstood();
  }

  void _nothingHeard() {
    if (_wakeMode) {
      unawaited(_toWaiting());
    } else {
      _nothingUnderstood();
    }
  }

  /// The recognizer ended with nothing it could use: a quiet stretch, or a
  /// failure. The orb listens again. A listen that ended at once is asked
  /// again after a wait that doubles each time up to a cap, so a recognizer
  /// that cannot start is not asked in a tight loop.
  void _nothingUnderstood() {
    if (state.orb.phase != OrbPhase.listening) return;
    final lasted = DateTime.now().difference(_listenStarted);
    if (_wakeMode && (lasted >= _timings.quickEnd || _quickEnds >= 1)) {
      _quickEnds = 0;
      unawaited(_toWaiting());
      return;
    }
    if (lasted >= _timings.quickEnd) {
      _quickEnds = 0;
      _listen();
      return;
    }
    _quickEnds++;
    var wait = _timings.retry * (1 << (_quickEnds - 1).clamp(0, 16));
    if (wait > _timings.retryCap) wait = _timings.retryCap;
    _relisten?.cancel();
    _relisten = Timer(wait, () {
      if (_left || _disposed) return;
      if (state.orb.phase == OrbPhase.listening) _listen();
    });
  }

  // ---- did I hear that right ----

  /// The recognizer is unsure of [text]: it is shown, and the orb listens for
  /// a yes or a no while it looks paused. A tap on the orb says it again.
  /// With no answer for [VoiceTimings.confirmWait] the question is dropped and
  /// the orb listens again.
  void _askConfirm(String text) {
    _orb(OrbEvent.needsConfirm);
    _confirm?.cancel();
    _relisten?.cancel();
    _set(state.copyWith(pending: text, heard: text, level: 0));
    _confirm = Timer(_timings.confirmWait, () {
      // Answered, tapped or left meanwhile: the question is already over.
      if (state.orb.reason != PauseReason.confirm) return;
      _relisten?.cancel();
      _endListen();
      unawaited(_input.cancel());
      _dropConfirm();
    });
    _listenForYes();
  }

  /// Listens for the answer to "Did I hear that right?". The phone's
  /// recognizer gives up on a quiet stretch after a couple of seconds, which
  /// is shorter than the question waits, so it is asked again until the
  /// question is over.
  void _listenForYes() {
    if (_left || _disposed || state.orb.reason != PauseReason.confirm) return;
    if (_waitForRelease(_listenForYes)) return;
    final id = ++_listenId;
    _listenStarted = DateTime.now();
    _grabUntil = _listenStarted.add(_timings.recognizerGrab);
    // The phone's recognizer still counts itself as listening after it has
    // handed over the sentence that was just heard, and a listen asked for
    // then is turned away without a word. So the finished listen is closed
    // first, and the one for the answer begins when that is done.
    scheduleMicrotask(() async {
      await _input.cancel();
      if (id != _listenId || _left || _disposed) return;
      unawaited(
        _input.listen(
          onHeard: (heard) {
            if (id == _listenId && heard.isFinal) _onAnswer(heard);
          },
          onEnd: (end) {
            if (id != _listenId) return;
            _endListen();
            _relisten?.cancel();
            _relisten = Timer(_timings.retry, _listenForYes);
          },
          onLevel: (level) {
            if (id == _listenId) _set(state.copyWith(level: level));
          },
        ),
      );
    });
  }

  /// Nobody answered the question: the sentence is dropped, and the orb goes
  /// back to listening.
  void _dropConfirm() {
    if (_left || _disposed) return;
    if (state.orb.reason != PauseReason.confirm) return;
    _orb(OrbEvent.orbTapped);
    _set(state.copyWith(clearPending: true));
    _afterTurn();
  }

  void _onAnswer(SpeechHeard heard) {
    final pending = state.pending;
    _confirm?.cancel();
    _endListen();
    unawaited(_input.cancel());
    if (pending == null || state.orb.reason != PauseReason.confirm) return;
    final text = heard.text.trim();
    switch (readAnswer(text)) {
      case SpokenAnswer.yes:
        unawaited(_submit(pending));
      case SpokenAnswer.no:
        _orb(OrbEvent.orbTapped);
        _set(state.copyWith(clearPending: true));
        if (state.orb.phase == OrbPhase.listening) {
          // Not inside the recognizer's own callback, which is not done yet.
          scheduleMicrotask(() {
            if (state.orb.phase == OrbPhase.listening) _listen();
          });
        }
      case SpokenAnswer.other:
        // The sentence said again, or something else: take it as a new one.
        if (text.isEmpty) return;
        _orb(OrbEvent.orbTapped);
        _set(state.copyWith(clearPending: true, heard: text));
        if (state.orb.phase == OrbPhase.listening) {
          _handle(_wordsToAct(heard), heard.confidence);
        }
    }
  }

  // ---- a turn ----

  /// Completes when the chat has no turn running, as after an interrupted
  /// turn winds down.
  Future<void> _chatIdle() {
    final idle = Completer<void>();
    final sub = ref.listen<bool>(chatControllerProvider.select((s) => s.busy), (
      _,
      busy,
    ) {
      if (!busy && !idle.isCompleted) idle.complete();
    });
    if (!_chat.state.busy && !idle.isCompleted) idle.complete();
    return idle.future.whenComplete(sub.close);
  }

  Future<void> _submit(String text, {bool unsure = false}) async {
    _confirm?.cancel();
    _relisten?.cancel();
    _callWait?.cancel();
    _endListen();
    unawaited(_input.cancel());
    // A question about a call waits: these words answer it, on the phone.
    if (_callHeld) {
      await _replyToCall(text);
      return;
    }
    final turn = ++_turnId;
    // The person has stopped speaking: the music comes back before the
    // command runs, so that a volume command works on the real volume.
    await _unduck();
    if (turn != _turnId) return;
    // "Contacts is off" was a statement, and the next sentence moves on.
    if (_chat.state.callPrompt is CallContactsOff) _dropHeldCall();
    _orb(OrbEvent.transcriptSent);
    _set(
      state.copyWith(
        heard: text,
        reply: '',
        spoken: '',
        clearPending: true,
        clearStep: true,
        clearUpFirst: true,
        clearFailure: true,
      ),
    );
    while (_chat.state.busy) {
      await _chatIdle();
      if (turn != _turnId) return;
    }
    final speak = ref.read(assistantSettingsProvider).spokenReplies;
    final before = _player.snapshot();
    final startedWith = before.current?.id;

    // A song that began to play while the assistant answers.
    void noteUpFirst() {
      if (turn != _turnId) return;
      final now = _player.snapshot();
      final current = now.current;
      if (now.playing && current != null && current.id != startedWith) {
        _set(state.copyWith(upFirst: current));
      }
    }

    final local = matchLocalCommand(text);
    final result = await _chat.send(
      text,
      voice: true,
      onStatus: (step, tool) {
        if (turn != _turnId) return;
        _set(state.copyWith(step: step, tool: tool));
      },
      onDelta: (delta) {
        if (turn != _turnId) return;
        _set(state.copyWith(reply: state.reply + delta));
      },
      onBoundary: noteUpFirst,
      // A call that is sure goes out at once, with no question: voice mode
      // lets go first, as it does for a yes.
      beforeLaunch: _beforeLaunch,
    );
    if (turn != _turnId) return;
    if (_isCallEnd(result.end)) {
      await _afterCall(turn, result, unsure: unsure);
      return;
    }
    if (result.end == TurnEnd.command && result.reply.isNotEmpty) {
      // What a command found or did, shown under the orb.
      _set(state.copyWith(reply: result.reply));
    }
    if (result.end == TurnEnd.local && local != null) {
      _set(state.copyWith(reply: _localLine(local)));
    }
    if (result.end == TurnEnd.songAsk) {
      // "Did you mean A or B?" is shown and said, and the orb listens for the
      // answer: the title, or the first or the second.
      _set(state.copyWith(reply: result.reply));
      if (speak) {
        await _say(result.reply);
        if (turn != _turnId) return;
      }
    }

    if (result.end == TurnEnd.failed) {
      final message = result.error?.message ?? 'Something went wrong';
      _set(state.copyWith(reply: message, failure: result.error));
      _orb(OrbEvent.failed);
      return;
    }

    // The one thing said aloud: a song started, by its title.
    final song = _startedSong(result, startedWith, before.playing);
    if (song != null) {
      final line = 'Playing ${song.title.trim()}';
      // A command's own line names the artist too, so the caption is the line
      // that is said. What the assistant wrote stays as it wrote it.
      final keep =
          result.end != TurnEnd.command && state.reply.trim().isNotEmpty;
      _set(state.copyWith(reply: keep ? null : line, upFirst: song));
      if (speak) {
        await _say(line);
        if (turn != _turnId) return;
      }
    }
    _orb(OrbEvent.replyFinished);
    _afterTurn();
  }

  /// The song this turn put on, or null when it put on none: it started no
  /// music, queued it behind the song that plays, or kept the same song going.
  TrackModel? _startedSong(
    TurnResult result,
    int? startedWith,
    bool wasPlaying,
  ) {
    if (!result.startedPlayback) return null;
    final now = _player.snapshot();
    final song = now.current;
    if (!now.playing || song == null) return null;
    if (wasPlaying && song.id == startedWith) return null;
    return song.title.trim().isEmpty ? null : song;
  }

  /// Says [line] over the music, which is lowered while it is said.
  Future<void> _say(String line) async {
    await _duck();
    _queue.add(line);
    await _queue.drained;
    await _unduck();
  }

  /// What the screen says of a command that ran on the phone. Nothing is said
  /// aloud for it.
  String _localLine(LocalCommand command) => switch (command) {
    LocalCommand.pause => 'Paused.',
    LocalCommand.next => 'Next song.',
    LocalCommand.previous => 'Previous song.',
    LocalCommand.shuffle => 'Shuffle is on.',
  };

  // ---- a call that waits for an answer ----

  bool _isCallEnd(TurnEnd end) =>
      end == TurnEnd.callAsk ||
      end == TurnEnd.callEnded ||
      end == TurnEnd.callOpened;

  /// A question about a call waits for an answer (not the line that says
  /// Contacts is off, which is a statement).
  bool get _callHeld {
    if (_left || _disposed) return false;
    final held = _chat.state.callPrompt;
    return held != null && held is! CallContactsOff;
  }

  /// Drops any question about a call, with the chat's own line, and clears it
  /// from the screen.
  void _dropHeldCall() {
    if (_chat.state.callPrompt != null) _chat.cancelCall();
    _set(state.copyWith(clearCall: true));
  }

  VoiceCallAsk _askOf(CallPrompt prompt) => switch (prompt) {
    CallConfirm() => VoiceCallAsk.confirm,
    CallChoose() => VoiceCallAsk.choose,
    CallExplain() || CallPhoneExplain() => VoiceCallAsk.explain,
    CallContactsOff() => VoiceCallAsk.off,
    CallWho() => VoiceCallAsk.who,
  };

  /// What a step of a call came to. [unsure] says the recognizer was not sure
  /// of the sentence that began the call.
  Future<void> _afterCall(
    int turn,
    TurnResult result, {
    bool unsure = false,
  }) async {
    switch (result.end) {
      case TurnEnd.callAsk:
        final prompt = _chat.state.callPrompt;
        if (prompt != null) {
          await _ask(turn, prompt, unsure);
          return;
        }
        await _sayEnded(turn, result.reply);
      case TurnEnd.callEnded:
        await _sayEnded(turn, result.reply);
      case TurnEnd.callOpened:
        // The phone app is open. Voice mode let go before it opened; if it
        // did not, it does now, and it keeps the music paused.
        if (!_left) await _beforeLaunch();
      default:
        // Nothing came of it (a step that was stopped or turned away).
        _orb(OrbEvent.replyFinished);
        _afterTurn();
    }
  }

  /// Shows and says the question, then waits for the answer.
  Future<void> _ask(int turn, CallPrompt prompt, bool unsure) async {
    final words = callWords(prompt, unsure: unsure);
    _callMisses = 0;
    _set(
      state.copyWith(
        call: VoiceCall(ask: _askOf(prompt), words: words),
        reply: '',
        spoken: '',
      ),
    );
    await _speakCall(words.say);
    if (turn != _turnId) return;
    if (prompt is CallContactsOff) {
      // A statement with a button, not a question: the orb listens as usual.
      _orb(OrbEvent.replyFinished);
      _afterTurn();
      return;
    }
    _orb(OrbEvent.callAsked);
    _awaitAnswer();
  }

  /// A step of a call ended with a sentence: it is shown, and said.
  Future<void> _sayEnded(int turn, String line) async {
    _set(state.copyWith(reply: line, spoken: '', clearCall: true));
    await _speakCall(line);
    if (turn != _turnId) return;
    _orb(OrbEvent.replyFinished);
    _afterTurn();
  }

  Future<void> _speakCall(String line) async {
    if (line.trim().isEmpty) return;
    if (!ref.read(assistantSettingsProvider).spokenReplies) return;
    await _say(line);
  }

  /// Listens for the answer to the question, for [VoiceTimings.confirmWait].
  /// A recognizer that gives up is asked again until the time is up. No
  /// answer cancels the call.
  void _awaitAnswer() {
    final gen = ++_callGen;
    _callWait?.cancel();
    _callWait = Timer(_timings.confirmWait, () => _callTimedOut(gen));
    _listenForAnswer(gen);
  }

  void _listenForAnswer(int gen) {
    if (_left || _disposed || gen != _callGen) return;
    if (_waitForRelease(() => _listenForAnswer(gen))) return;
    final id = ++_listenId;
    _listenStarted = DateTime.now();
    _grabUntil = _listenStarted.add(_timings.recognizerGrab);
    _relisten?.cancel();
    _set(state.copyWith(heard: '', level: 0));
    // The recognizer may still be handing over the last sentence: a listen
    // begun now would be ended with it, so it starts a moment later.
    scheduleMicrotask(() {
      if (id != _listenId || gen != _callGen || _left || _disposed) return;
      unawaited(
        _input.listen(
          onHeard: (heard) {
            if (id == _listenId && gen == _callGen && heard.isFinal) {
              _onCallHeard(heard);
            }
          },
          onEnd: (end) {
            if (id != _listenId || gen != _callGen) return;
            _endListen();
            _relistenForAnswer(gen);
          },
          onLevel: (level) {
            if (id == _listenId) _set(state.copyWith(level: level));
          },
        ),
      );
    });
  }

  void _relistenForAnswer(int gen) {
    _relisten?.cancel();
    _relisten = Timer(_timings.retry, () => _listenForAnswer(gen));
  }

  void _onCallHeard(SpeechHeard heard) {
    _endListen();
    unawaited(_input.cancel());
    final text = heard.text.trim();
    if (text.isEmpty) {
      _relistenForAnswer(_callGen);
      return;
    }
    _callWait?.cancel();
    _callGen++;
    unawaited(_replyToCall(text));
  }

  /// Nobody answered in time: the call is cancelled, quietly.
  void _callTimedOut(int gen) {
    if (gen != _callGen || _left || _disposed) return;
    _cancelByTap();
  }

  /// Cancels the call that waits (a tap on the orb, or no answer): nothing is
  /// paused or dialed, the chat's own line is shown and not said, and the orb
  /// listens again.
  void _cancelByTap() {
    _callGen++;
    _callWait?.cancel();
    _relisten?.cancel();
    _endListen();
    unawaited(_input.cancel());
    final line = _chat.state.callPrompt == null ? '' : _chat.cancelCall().reply;
    _set(state.copyWith(clearCall: true, reply: line));
    _orb(OrbEvent.orbTapped);
    if (state.orb.phase == OrbPhase.listening) _listen();
  }

  /// What was said is the answer to the question about a call. It is read
  /// here and never forwarded: a yes or a no, a card, or a name, and anything
  /// else is asked once more and then drops the call.
  Future<void> _replyToCall(String text) async {
    final turn = ++_turnId;
    await _unduck();
    if (turn != _turnId) return;
    final prompt = _chat.state.callPrompt;
    if (prompt == null) {
      _orb(OrbEvent.replyFinished);
      _afterTurn();
      return;
    }
    _set(state.copyWith(heard: text));
    final reply = readCallReply(text, prompt);
    switch ((reply.kind, prompt)) {
      case (CallReplyKind.yes, CallConfirm(:final id)):
        await _runCall(
          turn,
          () => _chat.confirmCall(id, beforeLaunch: _beforeLaunch),
        );
      case (CallReplyKind.yes, CallExplain(:final id)):
        await _runCall(
          turn,
          () => _chat.continueCall(id, beforeLaunch: _beforeLaunch),
        );
      case (CallReplyKind.yes, CallPhoneExplain(:final id)):
        await _runCall(
          turn,
          () => _chat.continuePhone(id, beforeLaunch: _beforeLaunch),
        );
      case (CallReplyKind.pick, _):
        await _runCall(
          turn,
          () => _chat.chooseCall(
            prompt.id,
            reply.index,
            thenConfirm: true,
            beforeLaunch: _beforeLaunch,
          ),
        );
      case (CallReplyKind.name, _):
        // "Who should I call?": the name goes through the same door as a call
        // sentence, which answers on the phone.
        final phrase = readCallPhrase(text);
        await _runCall(
          turn,
          () => _chat.send(
            phrase != null ? text : 'call $text',
            voice: true,
            beforeLaunch: _beforeLaunch,
          ),
        );
      case (CallReplyKind.no, _):
        await _runCall(turn, () async => _chat.cancelCall());
      default:
        await _askAgain(turn, prompt);
    }
  }

  /// Runs a step of the call the person answered, and shows how it came out.
  Future<void> _runCall(int turn, Future<TurnResult> Function() step) async {
    _callMisses = 0;
    _orb(OrbEvent.transcriptSent);
    _set(
      state.copyWith(clearCall: true, reply: '', spoken: '', clearStep: true),
    );
    final result = await step();
    if (turn != _turnId) return;
    await _afterCall(turn, result);
  }

  /// The answer was not clear: asks once more, then drops the call.
  Future<void> _askAgain(int turn, CallPrompt prompt) async {
    if (_callMisses >= 1) {
      await _runCall(turn, () async => _chat.cancelCall());
      return;
    }
    _callMisses++;
    await _speakCall(retryLine(prompt));
    if (turn != _turnId) return;
    _awaitAnswer();
  }

  /// The person confirmed: voice mode lets go before the phone app opens.
  /// Called by the chat just before the dialer is launched. The microphone and
  /// the audio are released, the music stays as it is (the chat has paused
  /// it) and is never given back, and the page closes.
  Future<void> _beforeLaunch() async {
    _keepPaused = true;
    _set(state.copyWith(handedOff: true, clearCall: true));
    await leave();
  }

  // ---- the music steps back ----

  /// Words were heard: lowers the music, and brings it back if no sentence
  /// follows them.
  void _ownerSpeaks() {
    unawaited(_duck());
    _duckRelease?.cancel();
    _duckRelease = Timer(_timings.duckRelease, () => unawaited(_unduck()));
  }

  Future<void> _duck() => _volume = _volume.then((_) => _lower());

  Future<void> _unduck() {
    _duckRelease?.cancel();
    return _volume = _volume.then((_) => _raise());
  }

  Future<void> _lower() async {
    if (_duckBase != null) return;
    try {
      final now = _player.snapshot();
      if (!now.playing) return;
      _duckBase = now.volume;
      _duckedTo = now.volume * duckShare;
      await _player.setVolume(_duckedTo!);
    } on Object {
      _duckBase = null;
      _duckedTo = null;
    }
  }

  Future<void> _raise() async {
    final base = _duckBase;
    final lowered = _duckedTo;
    if (base == null || lowered == null) return;
    _duckBase = null;
    _duckedTo = null;
    try {
      // A volume changed meanwhile, by a command or the person, is theirs.
      if ((_player.snapshot().volume - lowered).abs() > 0.01) return;
      await _player.setVolume(base);
    } on Object {
      // The music stays as it is; the person can turn it up.
    }
  }

  // ---- the person's taps ----

  /// A tap on the orb: talks over the voice, stops the thinking, wakes it from
  /// a pause, or looks again at a microphone that was off.
  Future<void> onOrbTap() async {
    if (_left) return;
    switch (state.orb.phase) {
      case OrbPhase.speaking:
      case OrbPhase.thinking:
        await _bargeIn();
      case OrbPhase.listening:
        // A listen that has heard nothing is asked for again: the way out of
        // a recognizer that went deaf while the orb says it listens. Words
        // being heard are not cut off.
        if (state.heard.trim().isEmpty) await _restartListen();
      case OrbPhase.paused:
        switch (state.orb.reason) {
          case PauseReason.micOff:
            await retryMic();
          case PauseReason.audioTaken:
            await _audio.begin();
            _focusHeld = true;
            _grabbed = false;
            _lostForGood = false;
            _wake();
          case PauseReason.call:
            _cancelByTap();
          default:
            _wake();
        }
    }
  }

  /// Lets go of the listen that runs and starts another.
  Future<void> _restartListen() async {
    final turn = _turnId;
    _relisten?.cancel();
    _endListen();
    await _input.cancel();
    if (_left || _disposed || turn != _turnId) return;
    if (state.orb.phase == OrbPhase.listening) _listen();
  }

  void _wake() {
    _turnId++;
    _confirm?.cancel();
    _relisten?.cancel();
    _endListen();
    unawaited(_input.cancel());
    unawaited(_unduck());
    _orb(OrbEvent.orbTapped);
    _set(
      state.copyWith(
        clearPending: true,
        clearFailure: true,
        reply: '',
        spoken: '',
        clearUpFirst: true,
      ),
    );
    if (state.orb.phase == OrbPhase.listening) _listen();
  }

  Future<void> _bargeIn() async {
    _turnId++;
    await _queue.stop();
    _chat.cancel();
    await _unduck();
    _set(state.copyWith(clearStep: true));
    if (_callHeld) {
      // A tap over the question goes straight to its answer.
      _orb(OrbEvent.callAsked);
      _awaitAnswer();
      return;
    }
    _orb(OrbEvent.orbTapped);
    if (state.orb.phase == OrbPhase.listening) _listen();
  }

  /// Looks at the microphone permission again, without a prompt, and starts
  /// listening when it is allowed now.
  Future<void> retryMic() async {
    final status = await _mic.status();
    if (_left || status != MicStatus.granted) return;
    await _begin();
  }

  Future<void> openMicSettings() => _mic.openSettings();

  /// The button under the orb: Contacts' settings when that is what is off,
  /// else the microphone's.
  Future<void> openSettings() async {
    final held = _chat.state.callPrompt;
    if (held is CallContactsOff) {
      await _chat.openCallSettings(held.id);
      _set(state.copyWith(clearCall: true));
      return;
    }
    await _mic.openSettings();
  }

  /// A call was handed to the dialer: voice mode never gives the music back.
  bool get keepPaused => _keepPaused;

  // ---- interruptions and leaving ----

  void _onFocus(AudioFocusChange change) {
    if (_left || _disposed) return;
    switch (change) {
      case AudioFocusChange.regained:
        _focusHeld = true;
        _grabbed = false;
        _focusReturn?.cancel();
        final next = _afterRelease;
        _afterRelease = null;
        next?.call();
        // A call ended: the orb waits for the wake word again. Not after
        // another app took the audio for good, which needs a tap.
        if (_wakeMode &&
            !_lostForGood &&
            state.orb.reason == PauseReason.audioTaken) {
          unawaited(_toWaiting());
        }
      case AudioFocusChange.lostForGood:
        _lostForGood = true;
        unawaited(_audioLost());
      case AudioFocusChange.lostForNow:
        _focusHeld = false;
        final now = DateTime.now();
        final until = _grabUntil;
        final saying = _speechUntil;
        if ((until != null && now.isBefore(until)) ||
            (saying != null && now.isBefore(saying))) {
          // The recognizer asked for the audio as it started to listen, or
          // the voice as it started to say a line. Both are part of this app,
          // so it is not another app, and the turn goes on. The audio is
          // given back when the listen or the line is done.
          _grabbed = true;
          return;
        }
        unawaited(_audioLost());
    }
  }

  /// A listen is over, whether the person finished, the recognizer gave up or
  /// the app cancelled it. The recognizer gives the audio back when it is
  /// done, so a loss that was put down to it must end soon after. If it does
  /// not, something else has the audio.
  void _endListen() {
    _listenId++;
    if (!_grabbed || _focusHeld) return;
    _startFocusReturn();
  }

  void _startFocusReturn() {
    _focusReturn?.cancel();
    _focusReturn = Timer(_timings.focusReturn, () {
      if (!_focusHeld) unawaited(_audioLost());
    });
  }

  Future<void> _audioLost() async {
    if (_left) return;
    _focusReturn?.cancel();
    _afterRelease = null;
    _grabbed = false;
    _turnId++;
    _callGen++;
    _endListen();
    _confirm?.cancel();
    _relisten?.cancel();
    _callWait?.cancel();
    await _queue.stop();
    _chat.cancel();
    // Another app has the audio: a question about a call is not answered by
    // whatever is heard next.
    _dropHeldCall();
    await _input.cancel();
    await _unduck();
    _orb(OrbEvent.audioLost);
  }

  /// Leaves voice mode: stops the voice, the request and the microphone, gives
  /// the audio back and the music its volume. The music itself is left as it
  /// is: after a call was handed to the dialer it stays paused. Safe to call
  /// more than once.
  Future<void> leave() async {
    if (_left) return;
    _left = true;
    _turnId++;
    _listenId++;
    _callGen++;
    _confirm?.cancel();
    _relisten?.cancel();
    _focusReturn?.cancel();
    _afterRelease = null;
    _callWait?.cancel();
    // Not awaited: the answer to a cancel carries nothing the next steps need.
    unawaited(_focusSub?.cancel());
    _focusSub = null;
    unawaited(_wakeSub?.cancel());
    _wakeSub = null;
    // A question about a call that still waits goes with the page, and
    // nothing is dialed. After a hand-off the call is already going: the turn
    // that opens the dialer is not stopped, or it would never open.
    if (!_keepPaused && !_disposed) _dropHeldCall();
    await _queue.stop();
    if (!_keepPaused) _chat.cancel();
    await _shutdownWake();
    await _input.cancel();
    await _unduck();
    if (_audioOpen) await _audio.end();
  }

  /// The detector lets go of the microphone and the model, for good.
  Future<void> _shutdownWake() async {
    if (!_wakeMode) return;
    await _releaseWake();
    try {
      await _detector.dispose();
    } on Object {
      // Gone either way.
    }
  }
}
