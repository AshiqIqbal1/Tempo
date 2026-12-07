import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/audio/handler.dart';

import '../support/audio_platform.dart';
import '../support/fakes.dart';

Future<void> settle() async {
  for (var i = 0; i < 100; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Tells the audio session plugin, as Android does, that its configuration
/// changed: what the session reports when something calls `configure`.
Future<void> configurationChanged(AudioSessionConfiguration c) async {
  const channel = MethodChannel('com.ryanheise.audio_session');
  final message = channel.codec.encodeMethodCall(
    MethodCall('onConfigurationChanged', [c.toJson()]),
  );
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(channel.name, message, (_) {});
  await settle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeAudioPlatform platform;
  late StreamController<AudioInterruptionEvent> focus;
  late TempoAudioHandler handler;

  setUp(() async {
    platform = FakeAudioPlatform.install();
    // The real audio session plugin code listens on this channel; only the
    // native side is missing.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.ryanheise.audio_session'),
          null,
        );
    focus = StreamController<AudioInterruptionEvent>.broadcast();
    handler = TempoAudioHandler(
      eqStore: FakeEqStore(),
      interruptions: focus.stream,
      becomingNoisy: const Stream.empty(),
    );
    await handler.setServer(Uri.parse('http://tempo.test:8081'));
    await handler.loadQueue([trackModel(1), trackModel(2)], 0);
    await settle();
  });

  tearDown(() => focus.close());

  Future<void> send(bool begin, AudioInterruptionType type) async {
    focus.add(AudioInterruptionEvent(begin, type));
    await settle();
  }

  group(
    'the music volume when something else takes the audio for a moment',
    () {
      test(
        'a duck and its end leave the volume where the person set it',
        () async {
          await handler.setVolumeLevel(0.5);
          await send(true, AudioInterruptionType.duck);
          await send(false, AudioInterruptionType.duck);
          expect(handler.volumeLevel, 0.5);
        },
      );

      test('many ducks never climb, however low the volume', () async {
        await handler.setVolumeLevel(0.2);
        for (var i = 0; i < 4; i++) {
          await send(true, AudioInterruptionType.duck);
          await send(false, AudioInterruptionType.duck);
        }
        expect(handler.volumeLevel, 0.2);
      });

      test(
        'a duck over the voice assistant volume keeps the lowered level',
        () async {
          // The voice controller lowers the music itself to a quarter.
          await handler.setVolumeLevel(0.125);
          await send(true, AudioInterruptionType.duck);
          await send(false, AudioInterruptionType.duck);
          expect(handler.volumeLevel, 0.125);
        },
      );
    },
  );

  group('the music when a call takes the audio', () {
    test('it pauses, and plays again when the audio is back', () async {
      await handler.play();
      await settle();
      expect(handler.player.playing, isTrue);
      await send(true, AudioInterruptionType.pause);
      expect(handler.player.playing, isFalse);
      await send(false, AudioInterruptionType.pause);
      expect(handler.player.playing, isTrue);
    });

    test('a pause by the person during it stays paused', () async {
      await handler.play();
      await settle();
      await send(true, AudioInterruptionType.pause);
      await handler.pause();
      await send(false, AudioInterruptionType.pause);
      expect(handler.player.playing, isFalse);
    });
  });

  group('the audio attributes of the music', () {
    const voice = AudioSessionConfiguration(
      androidAudioAttributes: AndroidAudioAttributes(
        contentType: AndroidAudioContentType.speech,
        usage: AndroidAudioUsage.assistant,
      ),
      androidAudioFocusGainType: AndroidAudioFocusGainType.gainTransient,
    );

    // Each set of attributes makes Android start a new audio session, which
    // drops the equalizer the person set. The music must never be given the
    // speech ones that voice mode puts on the shared audio session.
    test(
      'a queue loaded while voice mode holds the session is music',
      () async {
        await configurationChanged(voice);
        await handler.loadQueue([trackModel(3)], 0);
        await settle();
        expect(platform.audioAttributes, isNotEmpty);
        for (final a in platform.audioAttributes) {
          expect(a.usage, AndroidAudioUsage.media.value);
          expect(a.contentType, AndroidAudioContentType.music.index);
        }
      },
    );

    test('loading again does not start another audio session', () async {
      await configurationChanged(voice);
      final before = platform.audioAttributes.length;
      await handler.loadQueue([trackModel(3)], 0);
      await handler.loadQueue([trackModel(4)], 0);
      await settle();
      expect(platform.audioAttributes.length, before);
    });
  });
}
