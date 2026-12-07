import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/audio/interruptions.dart';

AudioInterruptionEvent begin(AudioInterruptionType t) =>
    AudioInterruptionEvent(true, t);
AudioInterruptionEvent end(AudioInterruptionType t) =>
    AudioInterruptionEvent(false, t);

void main() {
  late bool playing;
  late List<String> calls;
  late MusicInterruptions music;

  setUp(() {
    playing = true;
    calls = [];
    music = MusicInterruptions(
      isPlaying: () => playing,
      pause: () async {
        calls.add('pause');
        playing = false;
      },
      play: () async {
        calls.add('play');
        playing = true;
      },
    );
  });

  test('a duck, start to finish, leaves the music alone', () {
    music.onInterruption(begin(AudioInterruptionType.duck));
    music.onInterruption(end(AudioInterruptionType.duck));
    expect(calls, isEmpty);
    expect(playing, isTrue);
  });

  test('a call that takes the audio pauses the music and gives it back', () {
    music.onInterruption(begin(AudioInterruptionType.pause));
    expect(calls, ['pause']);
    music.onInterruption(end(AudioInterruptionType.pause));
    expect(calls, ['pause', 'play']);
    expect(playing, isTrue);
  });

  test('music that was not playing is not started when the audio returns', () {
    playing = false;
    music.onInterruption(begin(AudioInterruptionType.pause));
    music.onInterruption(end(AudioInterruptionType.pause));
    expect(calls, isEmpty);
  });

  test('a permanent loss pauses and does not start again by itself', () {
    music.onInterruption(begin(AudioInterruptionType.unknown));
    music.onInterruption(end(AudioInterruptionType.unknown));
    expect(calls, ['pause']);
    expect(playing, isFalse);
  });

  test('a person who pauses meanwhile is not overridden', () {
    music.onInterruption(begin(AudioInterruptionType.pause));
    music.userPaused();
    music.onInterruption(end(AudioInterruptionType.pause));
    expect(calls, ['pause']);
    expect(playing, isFalse);
  });

  test('a duck during a pause does not cancel the resume', () {
    music.onInterruption(begin(AudioInterruptionType.pause));
    music.onInterruption(begin(AudioInterruptionType.duck));
    music.onInterruption(end(AudioInterruptionType.pause));
    expect(calls, ['pause', 'play']);
  });

  test('unplugging the headphones pauses and is not resumed later', () {
    music.onBecomingNoisy();
    expect(calls, ['pause']);
    music.onInterruption(end(AudioInterruptionType.pause));
    expect(calls, ['pause']);
  });
}
