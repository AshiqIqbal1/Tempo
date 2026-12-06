import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/chat_controller.dart';
import 'package:tempo/src/assistant/chat_state.dart';
import 'package:tempo/src/assistant/device_voice.dart';
import 'package:tempo/src/assistant/orb_machine.dart';
import 'package:tempo/src/assistant/playback.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/sentence_splitter.dart';
import 'package:tempo/src/assistant/speech.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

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
    this.afterCommand = const Duration(seconds: 4),
    this.recognizerGrab = const Duration(milliseconds: 1500),
    this.focusReturn = const Duration(milliseconds: 1500),
  });

  /// How long the orb listens to nobody before it goes still.
  final Duration silence;

  /// How long voice mode stays after it said it started music, before it
  /// closes.
  final Duration afterMusic;

  /// How long voice mode stays after a command started music, before it
  /// closes. It is longer, so that the choice can be read and Undo tapped.
  final Duration afterCommand;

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
    this.heard = '',
    this.reply = '',
    this.pending,
    this.notice,
    this.undoId,
    this.level = 0,
    this.closing = false,
    this.canOpenSettings = false,
  });

  final OrbState orb;

  /// What the person said, live while they speak.
  final String heard;

  /// What the assistant said, or why it could not.
  final String reply;

  /// A heard sentence waiting to be confirmed or fixed.
  final String? pending;

  /// A line under the orb: "Music paused while listening".
  final String? notice;

  /// The command that Undo takes back, while it can be.
  final String? undoId;

  /// The microphone level, 0 to 1.
  final double level;

  /// The assistant started music and voice mode is about to close.
  final bool closing;

  /// The microphone is off and the phone's settings can turn it on.
  final bool canOpenSettings;

  VoiceState copyWith({
    OrbState? orb,
    String? heard,
    String? reply,
    String? pending,
    bool clearPending = false,
    String? notice,
    bool clearNotice = false,
    String? undoId,
    bool clearUndo = false,
    double? level,
    bool? closing,
    bool? canOpenSettings,
  }) => VoiceState(
    orb: orb ?? this.orb,
    heard: heard ?? this.heard,
    reply: reply ?? this.reply,
    pending: clearPending ? null : pending ?? this.pending,
    notice: clearNotice ? null : notice ?? this.notice,
    undoId: clearUndo ? null : undoId ?? this.undoId,
    level: level ?? this.level,
    closing: closing ?? this.closing,
    canOpenSettings: canOpenSettings ?? this.canOpenSettings,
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
  bool _disposed = false;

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
      _micOff('Microphone is off');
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

  void _micOff(String notice) {
    _orb(OrbEvent.micDenied);
    _set(state.copyWith(notice: notice, canOpenSettings: true));
  }

  Future<void> _begin() async {
    if (!_musicWasPlaying && _player.snapshot().playing) {
      _musicWasPlaying = true;
      // A recognizer cannot tell a song from the person, so the music stops.
      await _player.pause();
      _set(state.copyWith(notice: 'Music paused while listening'));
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
      _set(
        state.copyWith(
          notice: "The phone's speech recognition isn't available",
        ),
      );
      return;
    }
    _set(state.copyWith(canOpenSettings: false));
    _orb(OrbEvent.opened);
    _listen();
  }

  // ---- listening ----

  void _listen() {
    if (_left || _disposed) return;
    final id = ++_listenId;
    _grabUntil = DateTime.now().add(_timings.recognizerGrab);
    _silence?.cancel();
    _set(state.copyWith(heard: '', level: 0, clearPending: true));
    _silence = Timer(_timings.silence, () {
      if (id != _listenId) return;
      _endListen();
      unawaited(_input.cancel());
      _orb(OrbEvent.silenceTimeout);
      _set(state.copyWith(notice: 'Tap the orb to talk'));
    });
    unawaited(
      _input.listen(
        onHeard: (heard) {
          if (id == _listenId) _onHeard(id, heard);
        },
        onEnd: (end) {
          if (id == _listenId) _onEnd(end);
        },
        onLevel: (level) {
          if (id == _listenId) _set(state.copyWith(level: level));
        },
      ),
    );
  }

  void _onHeard(int id, SpeechHeard heard) {
    _silence?.cancel();
    _set(state.copyWith(heard: heard.text, clearNotice: true));
    if (!heard.isFinal) return;
    _endListen();
    final text = heard.text.trim();
    if (text.isEmpty) {
      _nothingUnderstood();
    } else if (isUnsure(heard.confidence)) {
      _orb(OrbEvent.needsConfirm);
      _set(state.copyWith(pending: text));
    } else {
      unawaited(_submit(text));
    }
  }

  void _onEnd(SpeechEnd end) {
    _endListen();
    _silence?.cancel();
    _nothingUnderstood();
  }

  void _nothingUnderstood() {
    _orb(OrbEvent.nothingUnderstood);
    if (state.orb.phase == OrbPhase.listening) {
      _listen();
    } else {
      _set(state.copyWith(notice: 'Tap the orb to talk'));
    }
  }

  // ---- a turn ----

  Future<void> _submit(String text) async {
    _silence?.cancel();
    _endListen();
    unawaited(_input.cancel());
    final turn = ++_turnId;
    _orb(OrbEvent.transcriptSent);
    _set(
      state.copyWith(
        heard: text,
        reply: '',
        clearPending: true,
        clearNotice: true,
        clearUndo: true,
      ),
    );
    final speak = ref.read(assistantSettingsProvider).spokenReplies;
    final splitter = SentenceSplitter();
    void say(List<String> sentences) {
      if (!speak || turn != _turnId) return;
      sentences.forEach(_queue.add);
    }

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
      onDelta: (delta) {
        if (turn != _turnId) return;
        _set(state.copyWith(reply: state.reply + delta));
        say(splitter.add(delta));
      },
      onBoundary: () => say(splitter.flush()),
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
    await _queue.drained;
    if (turn != _turnId) return;

    if (result.end == TurnEnd.failed) {
      final message = result.error?.message ?? 'Something went wrong';
      _set(state.copyWith(reply: message));
      // An assistant that is too slow is told to the person, not left in
      // silence.
      if (result.error?.code == 'assistant_slow') say([message]);
      _orb(OrbEvent.failed);
      return;
    }
    if (command && result.undoId != null) {
      _set(state.copyWith(undoId: result.undoId));
    }
    if (result.startedPlayback) {
      _assistantStartedPlayback = true;
      // Say so, then leave the music to play. The microphone stays shut: it
      // would hear the song.
      _orb(OrbEvent.replyFinished);
      _orb(OrbEvent.silenceTimeout);
      // With Close voice mode after music starts off, it waits paused until
      // the orb is tapped.
      if (!ref.read(assistantSettingsProvider).closeAfterMusic) return;
      _closing = Timer(
        command ? _timings.afterCommand : _timings.afterMusic,
        () {
          if (turn == _turnId) _set(state.copyWith(closing: true));
        },
      );
      return;
    }
    _orb(OrbEvent.replyFinished);
    if (state.orb.phase == OrbPhase.listening) _listen();
  }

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
    _orb(OrbEvent.orbTapped);
    _set(state.copyWith(clearNotice: true, clearPending: true));
    if (state.orb.phase == OrbPhase.listening) _listen();
  }

  Future<void> _bargeIn() async {
    _turnId++;
    await _queue.stop();
    _chat.cancel();
    _orb(OrbEvent.orbTapped);
    _set(state.copyWith(clearNotice: true));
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

  /// Takes back the command that was just done. The music that was playing
  /// before comes back when voice mode closes, and it listens again.
  Future<void> undo() async {
    final id = state.undoId;
    if (id == null || _left) return;
    _closing?.cancel();
    _set(state.copyWith(clearUndo: true));
    await _chat.undo(id);
    if (_left || _disposed) return;
    _assistantStartedPlayback = false;
    _set(state.copyWith(reply: 'Undone.'));
    // Music had closed the mic. Without music it is already listening.
    if (state.orb.phase == OrbPhase.paused) _wake();
  }

  /// The person confirms the line that was heard, as it is now (they may have
  /// edited it).
  Future<void> confirmTranscript(String text) async {
    if (state.pending == null) return;
    final fixed = text.trim();
    if (fixed.isEmpty) return discardTranscript();
    await _submit(fixed);
  }

  /// The person throws the line away and the orb listens again.
  Future<void> discardTranscript() async {
    if (state.pending == null) return;
    _set(state.copyWith(clearPending: true));
    _orb(OrbEvent.orbTapped);
    if (state.orb.phase == OrbPhase.listening) _listen();
  }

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
    await _queue.stop();
    _chat.cancel();
    await _input.cancel();
    _orb(OrbEvent.audioLost);
    _set(state.copyWith(notice: 'Paused: another app is using the audio'));
  }

  /// Leaves voice mode: stops the voice, the request and the microphone, gives
  /// the audio back, and restores the music unless the assistant started
  /// something. Safe to call more than once.
  Future<void> leave() async {
    if (_left) return;
    _left = true;
    _turnId++;
    _listenId++;
    _silence?.cancel();
    _closing?.cancel();
    _focusReturn?.cancel();
    // Not awaited: the answer to a cancel carries nothing the next steps need.
    unawaited(_focusSub?.cancel());
    _focusSub = null;
    await _queue.stop();
    _chat.cancel();
    await _input.cancel();
    if (_audioOpen) await _audio.end();
    if (_musicWasPlaying && !_assistantStartedPlayback) {
      try {
        await _player.resume();
      } on Object {
        // The music stays paused; the person can press play.
      }
    }
  }
}
