import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The music player must not do two things on its own, because on a phone each
/// one changes how loud the music is while voice mode is open:
///
/// * handle interruptions: just_audio would double the volume whenever the
///   audio comes back from a duck, and the speech service ducks the music
///   around every listen. [MusicInterruptions] handles them without touching
///   the volume.
/// * copy the audio attributes of the shared audio session: voice mode sets
///   speech ones, and every change starts a new Android audio session, which
///   drops the equalizer.
///
/// The Android-only listeners cannot run in a unit test, so the settings that
/// switch them off are guarded here.
void main() {
  final source = File('lib/src/audio/handler.dart').readAsStringSync();

  test('the player does not handle interruptions itself', () {
    expect(source, contains('handleInterruptions: false'));
  });

  test('the player does not copy the audio session attributes', () {
    expect(source, contains('androidApplyAudioAttributes: false'));
  });
}
