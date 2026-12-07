import 'package:audio_session/audio_session.dart';

/// What the music does when something else takes the phone's audio for a
/// moment: a call or an alarm pauses it and it carries on afterwards, the
/// headphones coming out pauses it for good.
///
/// This stands in for the handling `just_audio` has built in, because that one
/// also changes the player's volume. It halves the volume only for game audio
/// when another app asks the music to duck, yet doubles it whenever the audio
/// comes back from a duck of any kind. In voice mode the phone's speech service
/// takes the audio for a moment around every listen, so each one left the music
/// louder than the person had set it. A duck is left alone here: the music's
/// volume is only ever changed by the person, by a voice command, or by voice
/// mode lowering and restoring it itself.
class MusicInterruptions {
  MusicInterruptions({
    required this._isPlaying,
    required this._pause,
    required this._play,
  });

  final bool Function() _isPlaying;
  final Future<void> Function() _pause;
  final Future<void> Function() _play;

  /// The music was paused by an interruption that will hand the audio back.
  bool _resumeWhenBack = false;

  void onInterruption(AudioInterruptionEvent event) {
    if (event.begin) {
      switch (event.type) {
        case AudioInterruptionType.duck:
          break;
        case AudioInterruptionType.pause:
        case AudioInterruptionType.unknown:
          if (_isPlaying()) {
            _resumeWhenBack = true;
            _pause();
          }
      }
      return;
    }
    switch (event.type) {
      case AudioInterruptionType.duck:
        break;
      case AudioInterruptionType.pause:
        if (_resumeWhenBack) _play();
        _resumeWhenBack = false;
      case AudioInterruptionType.unknown:
        _resumeWhenBack = false;
    }
  }

  /// The headphones were unplugged.
  void onBecomingNoisy() {
    _resumeWhenBack = false;
    if (_isPlaying()) _pause();
  }

  /// The person paused: whatever else happens, the music stays paused.
  void userPaused() => _resumeWhenBack = false;
}
