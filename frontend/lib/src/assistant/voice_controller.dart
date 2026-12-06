import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/device_voice.dart';
import 'package:tempo/src/assistant/local_commands.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/playback.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/sentence_splitter.dart';
import 'package:tempo/src/assistant/speech.dart';
import 'package:tempo/src/assistant/spoken_answer.dart';
import 'package:tempo/src/assistant/voice_ports.dart';
import 'package:tempo/src/models/track.dart';

final speechInputProvider = Provider<SpeechInput>((ref) => SpeechToTextInput());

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

/// The waits of voice mode.
class VoiceTimings {
  const VoiceTimings({
    this.silence = const Duration(seconds: 8),
    this.afterMusic = const Duration(milliseconds: 1500),
    this.recognizerGrab = const Duration(milliseconds: 1500),
    this.focusReturn = const Duration(milliseconds: 1500),
  });

  /// How long the orb listens to nobody before it goes still.
  final Duration silence;

  /// How long voice mode stays after it said it started music, before it
  /// closes, for an assistant turn and for a command alike. Undo is in the
  /// chat, so nothing here waits for it.
  final Duration afterMusic;

  /// How long after a listen starts a loss of the audio is taken to be the
  /// phone's recognizer asking for it. The recognizer asked 40 to 125 ms after
  /// the listen started on the phone this was measured on.
  final Duration recognizerGrab;

  /// How long the audio may take to come back after the recognizer is done
  /// before it is taken that another app has it.
  final Duration focusReturn;
}

final voiceTimingsProvider = Provider<VoiceTimings>(
  (ref) => const VoiceTimings(),
);

/// Whether the microphone prompt has been shown and refused during this run
/// of the app. It is not asked again until the app restarts: the person's
/// "no" is not a question to repeat each time voice mode opens.
final micPromptRefusedProvider = StateProvider<bool>((ref) => false);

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
    this.musicPaused = false,
    this.level = 0,
    this.willClose = false,
    this.closing = false,
    this.canOpenSettings = false,
    this.noRecognizer = false,
  });

  final OrbState orb;

  /// Voice mode has just opened and does not know yet whether it can listen.
  /// It is drawn as listening, as the board opens, and drops to the mic off
  /// look if it cannot.
  final bool opening;

  /// What the person said, live while they speak.
  final String heard;

  /// What the assistant said, as it arrives.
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

  /// The song the assistant started, for the Up first row.
  final TrackModel? upFirst;

  /// Why the last turn failed.
  final ChatError? failure;

  /// Voice mode stopped music that was playing, and will bring it back.
  final bool musicPaused;

  /// The microphone level, 0 to 1.
  final double level;

  /// The assistant started music and voice mode is waiting to close.
  final bool willClose;

  /// The wait is over and the page should close.
  final bool closing;

  /// The microphone is off and the phone's settings can turn it on.
  final bool canOpenSettings;

  /// The phone has no speech recognition to listen with.
  final bool noRecognizer;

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
    bool? musicPaused,
    double? level,
    bool? willClose,
    bool? closing,
    bool? canOpenSettings,
    bool? noRecognizer,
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
    musicPaused: musicPaused ?? this.musicPaused,
    level: level ?? this.level,
    willClose: willClose ?? this.willClose,
    closing: closing ?? this.closing,
    canOpenSettings: canOpenSettings ?? this.canOpenSettings,
    noRecognizer: noRecognizer ?? this.noRecognizer,
  );
}

final voiceControllerProvider =
    NotifierProvider.autoDispose<VoiceController, VoiceState>(
      VoiceController.new,
    );

/// Voice mode: listens, sends what was heard, speaks the reply, and listens
/// again, hands free.
///
/// The orb's state comes from [reduceOrb]. Everything that takes time is
/// guarded by a counter, so a result, a sentence or a reply that arrives after
/// the person talked over it, after silence, or after leaving is dropped.
class VoiceController extends AutoDisposeNotifier<VoiceState> {
  late SpeechQueue _queue;
  late SpeechClient _speech;
  Timer? _silence;
  Timer? _relisten;
  Timer? _closing;
  Timer? _focusReturn;
  StreamSubscription<AudioFocusChange>? _focusSub;
  int _listenId = 0;
  int _turnId = 0;
  bool _started = false;
  bool _audioOpen = false;
  bool _left = false;
  bool _musicWasPlaying = false;
  bool _assistantStartedPlayback = false;

  // The person asked for the music to stop ("pause"), so leaving does not
  // start it again.
  bool _keepPaused = false;
  bool _disposed = false;
  DateTime _listenStarted = DateTime.fromMillisecondsSinceEpoch(0);

  // The audio focus voice mode holds, as the audio session reported it. The
  // phone's recognizer takes the focus for itself while it listens, which the
  // session reports as a loss. [_grabUntil] ends the moment after a listen
  // starts in which a loss is put down to the recognizer, and [_grabbed] says
  // one was.
  bool _focusHeld = true;
  bool _grabbed = false;
  DateTime? _grabUntil;

  // Taken once, in build: leaving runs while the provider is being disposed,
  // and a provider cannot be read after that.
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
    _silence?.cancel();
    _relisten?.cancel();
    _closing?.cancel();
    _focusReturn?.cancel();
    _focusSub = null;
    _focusHeld = true;
    _grabbed = false;
    _grabUntil = null;
    _listenId = 0;
    _turnId = 0;
    _started = false;
    _audioOpen = false;
    _left = false;
    _musicWasPlaying = false;
    _assistantStartedPlayback = false;
    _keepPaused = false;
    _disposed = false;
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
    if (next != state.orb) state = state.copyWith(orb: next);
  }

  /// The caption follows the voice: each sentence joins it as it is said.
  void _onSentence(String sentence) {
    if (_disposed) return;
    final soFar = state.spoken;
    _set(state.copyWith(spoken: soFar.isEmpty ? sentence : '$soFar $sentence'));
  }

  // ---- opening ----

  /// Opens voice mode: checks the microphone, pauses the music, and starts
  /// listening.
  Future<void> start() async {
    if (_started || _left) return;
    _started = true;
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
    if (!_musicWasPlaying && _player.snapshot().playing) {
      _musicWasPlaying = true;
      // A recognizer cannot tell a song from the person, so the music stops.
      await _player.pause();
      _set(state.copyWith(musicPaused: true));
    }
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
    _orb(OrbEvent.opened);
    _listen();
  }

  // ---- listening ----

  /// Starts a listen. A [fresh] one opens the silence window; one that goes
  /// on after the recognizer gave up keeps the window it is in, so the orb
  /// pauses after one stretch of silence, whatever the phone's recognizer
  /// does underneath.
  void _listen({bool fresh = true}) {
    if (_left || _disposed) return;
    final id = ++_listenId;
    _listenStarted = DateTime.now();
    _grabUntil = _listenStarted.add(_timings.recognizerGrab);
    _relisten?.cancel();
    if (fresh) {
      _silence?.cancel();
      _silence = Timer(_timings.silence, _onSilence);
    }
    _set(state.copyWith(heard: '', level: 0, clearPending: true));
    unawaited(
      _input.listen(
        onHeard: (heard) {
          if (id == _listenId) _onHeard(heard);
        },
        onEnd: (end) {
          if (id == _listenId) _onEnd();
        },
        onLevel: (level) {
          if (id == _listenId) _set(state.copyWith(level: level));
        },
      ),
    );
  }

  void _onSilence() {
    if (_left || _disposed) return;
    _endListen();
    _relisten?.cancel();
    unawaited(_input.cancel());
    _orb(OrbEvent.silenceTimeout);
  }

  void _onHeard(SpeechHeard heard) {
    _silence?.cancel();
    final words = heard.text.trim().isNotEmpty;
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
    _handle(heard.text.trim(), heard.confidence);
  }

  void _handle(String text, double confidence) {
    if (text.isEmpty) {
      _nothingUnderstood();
    } else if (isUnsure(confidence)) {
      _askConfirm(text);
    } else {
      unawaited(_submit(text));
    }
  }

  void _onEnd() {
    _endListen();
    _nothingUnderstood();
  }

  /// The recognizer ended with nothing it could use. The window of silence is
  /// still running, so the orb listens again until it ends.
  void _nothingUnderstood() {
    if (state.orb.phase != OrbPhase.listening) return;
    // A recognizer that fails at once would be asked again in a tight loop.
    final lasted = DateTime.now().difference(_listenStarted);
    if (lasted > const Duration(seconds: 1)) {
      _listen(fresh: false);
    } else {
      _relisten?.cancel();
      _relisten = Timer(const Duration(milliseconds: 400), () {
        if (state.orb.phase == OrbPhase.listening) _listen(fresh: false);
      });
    }
  }

  // ---- did I hear that right ----

  /// The recognizer is unsure of [text]: it is shown, and the orb listens for
  /// a yes or a no while it looks paused. A tap on the orb says it again.
  void _askConfirm(String text) {
    _orb(OrbEvent.needsConfirm);
    final id = ++_listenId;
    _listenStarted = DateTime.now();
    _grabUntil = _listenStarted.add(_timings.recognizerGrab);
    _silence?.cancel();
    _set(state.copyWith(pending: text, heard: text, level: 0));
    _silence = Timer(_timings.silence, () {
      if (id != _listenId) return;
      _endListen();
      unawaited(_input.cancel());
    });
    // The recognizer may still be handing over the sentence that was just
    // heard, and a listen begun now would be ended with it: wait a moment.
    scheduleMicrotask(() {
      if (id != _listenId || _left || _disposed) return;
      unawaited(
        _input.listen(
          onHeard: (heard) {
            if (id == _listenId && heard.isFinal) _onAnswer(heard);
          },
          onEnd: (end) {
            if (id != _listenId) return;
            _endListen();
            _silence?.cancel();
          },
          onLevel: (level) {
            if (id == _listenId) _set(state.copyWith(level: level));
          },
        ),
      );
    });
  }

  void _onAnswer(SpeechHeard heard) {
    final pending = state.pending;
    _silence?.cancel();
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
          _handle(text, heard.confidence);
        }
    }
  }

  // ---- a turn ----

  Future<void> _submit(String text) async {
    _silence?.cancel();
    _relisten?.cancel();
    _endListen();
    unawaited(_input.cancel());
    final turn = ++_turnId;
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
        willClose: false,
      ),
    );
    final speak = ref.read(assistantSettingsProvider).spokenReplies;
    final splitter = SentenceSplitter();
    final startedWith = _player.snapshot().current?.id;
    void say(List<String> sentences) {
      if (!speak || turn != _turnId) return;
      sentences.forEach(_queue.add);
    }

    // A song that began to play while the reply is being said.
    void noteUpFirst() {
      if (turn != _turnId) return;
      final now = _player.snapshot();
      final current = now.current;
      if (now.playing && current != null && current.id != startedWith) {
        _set(state.copyWith(upFirst: current));
      }
    }

    final local = matchLocalCommand(text);

    // What a command said before it started, so it is not said twice.
    String? announced;
    final result = await _chat.send(
      text,
      voice: true,
      onAnnounce: (line) async {
        if (turn != _turnId) return false;
        announced = line;
        _set(state.copyWith(reply: line));
        say([line]);
        // The choice is said before the music starts. A tap or a loss of the
        // audio while it is said means the person does not want it.
        await _queue.drained;
        return turn == _turnId;
      },
      onStatus: (step, tool) {
        if (turn != _turnId) return;
        _set(state.copyWith(step: step, tool: tool));
      },
      onDelta: (delta) {
        if (turn != _turnId) return;
        _set(state.copyWith(reply: state.reply + delta));
        say(splitter.add(delta));
      },
      onBoundary: () {
        say(splitter.flush());
        noteUpFirst();
      },
    );
    if (turn != _turnId) return;
    say(splitter.flush());
    final command = result.end == TurnEnd.command;
    if (command && result.reply.isNotEmpty && result.reply != announced) {
      // An answer or a failure of a command, which had nothing to announce
      // before it was done.
      _set(state.copyWith(reply: result.reply));
      say([result.reply]);
    }
    if (result.end == TurnEnd.local && local != null) {
      // Nothing said what was done, so the orb says it.
      final line = _localLine(local);
      _keepPaused = local == LocalCommand.pause;
      _set(state.copyWith(reply: line));
      say([line]);
    }
    await _queue.drained;
    if (turn != _turnId) return;

    if (result.end == TurnEnd.failed) {
      final message = result.error?.message ?? 'Something went wrong';
      _set(state.copyWith(reply: message, failure: result.error));
      // An assistant that is too slow is told to the person, not left in
      // silence.
      if (result.error?.code == 'assistant_slow') say([message]);
      _orb(OrbEvent.failed);
      return;
    }
    if (result.startedPlayback) {
      _assistantStartedPlayback = true;
      _keepPaused = false;
      // Say so, then leave the music to play. The microphone stays shut: it
      // would hear the song.
      _orb(OrbEvent.replyFinished);
      _orb(OrbEvent.silenceTimeout);
      final closes = ref.read(assistantSettingsProvider).closeAfterMusic;
      _set(
        state.copyWith(willClose: closes, upFirst: _player.snapshot().current),
      );
      // With Close voice mode after music starts off, it waits paused until
      // the orb is tapped.
      if (!closes) return;
      _closing = Timer(_timings.afterMusic, () {
        if (turn == _turnId) _set(state.copyWith(closing: true));
      });
      return;
    }
    _orb(OrbEvent.replyFinished);
    if (state.orb.phase == OrbPhase.listening) _listen();
  }

  String _localLine(LocalCommand command) => switch (command) {
    LocalCommand.pause => 'Paused.',
    LocalCommand.next => 'Next song.',
    LocalCommand.previous => 'Previous song.',
    LocalCommand.shuffle => 'Shuffle is on.',
  };

  // ---- the person's taps ----

  /// A tap on the orb: talks over the voice, stops the thinking, wakes it from
  /// paused, or looks again at a microphone that was off.
  Future<void> onOrbTap() async {
    if (_left) return;
    switch (state.orb.phase) {
      case OrbPhase.speaking:
      case OrbPhase.thinking:
        await _bargeIn();
      case OrbPhase.listening:
        break;
      case OrbPhase.paused:
        switch (state.orb.reason) {
          case PauseReason.micOff:
            await retryMic();
          case PauseReason.audioTaken:
            await _audio.begin();
            _focusHeld = true;
            _grabbed = false;
            _wake();
          default:
            _wake();
        }
    }
  }

  void _wake() {
    _turnId++;
    _closing?.cancel();
    _relisten?.cancel();
    _endListen();
    unawaited(_input.cancel());
    _orb(OrbEvent.orbTapped);
    _set(
      state.copyWith(
        clearPending: true,
        clearFailure: true,
        willClose: false,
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
    _orb(OrbEvent.orbTapped);
    _set(state.copyWith(clearStep: true));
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

  // ---- interruptions and leaving ----

  void _onFocus(AudioFocusChange change) {
    if (_left || _disposed) return;
    switch (change) {
      case AudioFocusChange.regained:
        _focusHeld = true;
        _grabbed = false;
        _focusReturn?.cancel();
      case AudioFocusChange.lostForGood:
        unawaited(_audioLost());
      case AudioFocusChange.lostForNow:
        _focusHeld = false;
        final until = _grabUntil;
        if (until != null && DateTime.now().isBefore(until)) {
          // The recognizer asked for the audio as it started to listen. It
          // is part of this app, so it is not another app, and the listen
          // goes on.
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
    _focusReturn?.cancel();
    _focusReturn = Timer(_timings.focusReturn, () {
      if (!_focusHeld) unawaited(_audioLost());
    });
  }

  Future<void> _audioLost() async {
    if (_left) return;
    _focusReturn?.cancel();
    _grabbed = false;
    _turnId++;
    _endListen();
    _silence?.cancel();
    _relisten?.cancel();
    await _queue.stop();
    _chat.cancel();
    await _input.cancel();
    _orb(OrbEvent.audioLost);
  }

  /// Leaves voice mode: stops the voice, the request and the microphone, gives
  /// the audio back, and restores the music unless the assistant started
  /// something or the person asked for it to stay paused. Safe to call more
  /// than once.
  Future<void> leave() async {
    if (_left) return;
    _left = true;
    _turnId++;
    _listenId++;
    _silence?.cancel();
    _relisten?.cancel();
    _closing?.cancel();
    _focusReturn?.cancel();
    // Not awaited: the answer to a cancel carries nothing the next steps need.
    unawaited(_focusSub?.cancel());
    _focusSub = null;
    await _queue.stop();
    _chat.cancel();
    await _input.cancel();
    if (_audioOpen) await _audio.end();
    if (_musicWasPlaying && !_assistantStartedPlayback && !_keepPaused) {
      try {
        await _player.resume();
      } on Object {
        // The music stays paused; the person can press play.
      }
    }
  }
}
