import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/playback.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/voice_controller.dart';
import 'package:tempo/src/assistant/voice_ports.dart';

class DictationState {
  const DictationState({
    this.text = '',
    this.listening = false,
    this.heardFinal = false,
    this.notice,
    this.canOpenSettings = false,
    this.level = 0,
    this.musicPaused = false,
    this.heardNothing = false,
  });

  /// What has been heard so far, live while the person speaks.
  final String text;
  final bool listening;

  /// The recognizer finished with these words.
  final bool heardFinal;

  /// Why nothing is being heard, in words for the person.
  final String? notice;

  /// The microphone is off and the phone's settings can turn it on.
  final bool canOpenSettings;
  final double level;

  /// The music is paused because the person is dictating, and comes back when
  /// they stop. False when it was not playing, or the person changed it.
  final bool musicPaused;

  /// The listen ended and the recognizer heard no words.
  final bool heardNothing;

  DictationState copyWith({
    String? text,
    bool? listening,
    bool? heardFinal,
    String? notice,
    bool clearNotice = false,
    bool? canOpenSettings,
    double? level,
    bool? musicPaused,
    bool? heardNothing,
  }) => DictationState(
    text: text ?? this.text,
    listening: listening ?? this.listening,
    heardFinal: heardFinal ?? this.heardFinal,
    notice: clearNotice ? null : notice ?? this.notice,
    canOpenSettings: canOpenSettings ?? this.canOpenSettings,
    level: level ?? this.level,
    musicPaused: musicPaused ?? this.musicPaused,
    heardNothing: heardNothing ?? this.heardNothing,
  );
}

final dictationControllerProvider =
    NotifierProvider.autoDispose<Dictation, DictationState>(Dictation.new);

/// The microphone button of the chat box: speech into the box, for the person
/// to read, fix and send. Nothing is sent from here.
///
/// A recognizer cannot tell a song from the person, so music that is playing
/// is paused while it listens, and goes on when listening ends, however it
/// ends.
class Dictation extends AutoDisposeNotifier<DictationState> {
  late SpeechInput _input;
  late MicPermission _mic;
  late PlaybackPort _player;
  int _id = 0;
  bool _disposed = false;
  Timer? _finishGuard;

  // Dictation paused the music, on this track, and has not given it back.
  bool _held = false;
  int? _heldTrack;
  Future<void>? _pausing;

  @override
  DictationState build() {
    _id = 0;
    _disposed = false;
    _finishGuard = null;
    _held = false;
    _heldTrack = null;
    _pausing = null;
    _input = ref.read(speechInputProvider);
    _mic = ref.read(micPermissionProvider);
    _player = ref.read(playbackPortProvider);
    ref.onDispose(() {
      _disposed = true;
      _id++;
      _finishGuard?.cancel();
      unawaited(_input.cancel());
      unawaited(_giveBack());
    });
    return const DictationState();
  }

  void _set(DictationState next) {
    if (!_disposed) state = next;
  }

  /// The microphone button: starts listening, or stops and keeps the words.
  Future<void> toggle() async {
    if (state.listening) {
      _id++;
      await _input.stop();
      _listeningEnded();
      return;
    }
    await _start();
  }

  /// Starts listening, as the microphone button does when it is not listening.
  /// Checks the permission and the recognizer first, and says why in
  /// [DictationState.notice] when it cannot.
  Future<void> begin() async {
    if (state.listening) return;
    await _start();
  }

  /// Ends a listen the way a lifted finger does: tells the recognizer to stop
  /// and gives it a moment to deliver the last words, then takes what was
  /// heard. A start still waiting (for the permission prompt, say) is dropped.
  Future<void> finish() async {
    if (!state.listening) {
      clear();
      return;
    }
    final id = _id;
    _finishGuard?.cancel();
    // A recognizer that never answers a stop must not leave the box waiting.
    _finishGuard = Timer(_finishWait, () {
      if (id != _id || _disposed) return;
      _id++;
      unawaited(_input.cancel());
      _listeningEnded();
    });
    await _input.stop();
  }

  /// How long a stopped recognizer has to deliver its last words.
  static const _finishWait = Duration(milliseconds: 3000);

  Future<void> _start() async {
    final id = ++_id;
    var status = await _mic.status();
    if (id != _id || _disposed) return;
    if (status == MicStatus.denied && !ref.read(micPromptRefusedProvider)) {
      status = await _mic.request();
      if (id != _id || _disposed) return;
      if (status != MicStatus.granted) {
        ref.read(micPromptRefusedProvider.notifier).state = true;
      }
    }
    if (status != MicStatus.granted) {
      _set(
        state.copyWith(
          notice: 'Microphone is off',
          canOpenSettings: true,
          listening: false,
        ),
      );
      return;
    }
    final ready = await _input.initialize();
    if (id != _id || _disposed) return;
    if (!ready) {
      _set(
        state.copyWith(
          notice: "The phone's speech recognition isn't available",
          canOpenSettings: false,
        ),
      );
      return;
    }
    // The song would be heard as speech, so it stops before the recognizer
    // starts. Whoever ended this start while it waited (a clear, a tap, the
    // page closing) has given the music back already.
    await _holdMusic();
    if (id != _id || _disposed) return;
    _set(
      DictationState(
        listening: true,
        text: state.heardFinal ? '' : state.text,
        musicPaused: _held,
      ),
    );
    unawaited(
      _input.listen(
        onHeard: (heard) {
          if (id != _id) return;
          final next = state.copyWith(
            text: heard.text,
            heardFinal: heard.isFinal,
            listening: !heard.isFinal,
            clearNotice: true,
          );
          if (heard.isFinal) {
            _listeningEnded(from: next);
          } else {
            _set(next);
          }
        },
        onEnd: (end) {
          if (id != _id) return;
          _id++;
          switch (end) {
            case SpeechEnd.finished:
              _listeningEnded();
            case SpeechEnd.nothingHeard:
              _listeningEnded(
                notice: "I didn't catch that. Tap the mic to try again.",
                heardNothing: true,
              );
            case SpeechEnd.failed:
              _listeningEnded(
                notice: "The phone's speech recognition isn't working now",
              );
          }
        },
        onLevel: (level) {
          if (id == _id) _set(state.copyWith(level: level));
        },
      ),
    );
  }

  /// Forgets the words and any notice, and stops listening.
  void clear() {
    _id++;
    _finishGuard?.cancel();
    unawaited(_input.cancel());
    _set(const DictationState());
    unawaited(_giveBack());
  }

  /// Listening is over, however it ended: the state is [from] (or the one now)
  /// with listening off and the music no longer held, and the music goes on.
  void _listeningEnded({
    DictationState? from,
    String? notice,
    bool heardNothing = false,
  }) {
    if (_disposed) return;
    _finishGuard?.cancel();
    _set(
      (from ?? state).copyWith(
        listening: false,
        level: 0,
        notice: notice,
        musicPaused: false,
        heardNothing: heardNothing,
      ),
    );
    unawaited(_giveBack());
  }

  /// Pauses the music when it is playing, and remembers that dictation did.
  Future<void> _holdMusic() async {
    if (_held) return;
    try {
      final now = _player.snapshot();
      final track = now.current;
      if (!now.playing || track == null) return;
      _held = true;
      _heldTrack = track.id;
      final pausing = _player.pause();
      _pausing = pausing;
      await pausing;
    } on Object {
      // The music plays on and the person speaks over it: not worth a notice.
      _held = false;
      _heldTrack = null;
    }
  }

  /// Plays the music again, when dictation paused it and nothing has touched
  /// the player since: the same track, still paused. A song the person chose
  /// meanwhile is theirs to leave alone.
  Future<void> _giveBack() async {
    if (!_held) return;
    final track = _heldTrack;
    _held = false;
    _heldTrack = null;
    try {
      // A pause that is still on its way must land first, or it would land on
      // top of this.
      await _pausing;
      final now = _player.snapshot();
      if (!now.playing && now.current?.id == track) await _player.resume();
    } on Object {
      // The music stays paused; the person can press play.
    }
  }

  Future<void> openSettings() => _mic.openSettings();
}
