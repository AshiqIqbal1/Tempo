import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/assistant/storage.dart';

Future<PrefsAssistantStorage> _storage([
  Map<String, Object> saved = const {},
]) async {
  SharedPreferences.setMockInitialValues(saved);
  return PrefsAssistantStorage(await SharedPreferences.getInstance());
}

void main() {
  group('AssistantSettings', () {
    test('speak and show captions unless told not to', () {
      const s = AssistantSettings();
      expect(s.spokenReplies, isTrue);
      expect(s.captions, isTrue);
      expect(s.voiceName, isNull);
    });

    test('place calls directly is on unless the person turned it off', () {
      expect(const AssistantSettings().placeCallsDirectly, isTrue);
      final off = const AssistantSettings().copyWith(placeCallsDirectly: false);
      expect(off.placeCallsDirectly, isFalse);
      expect(off, isNot(const AssistantSettings()));
      expect(off.hashCode, isNot(const AssistantSettings().hashCode));
      expect(off.copyWith(spokenReplies: false).placeCallsDirectly, isFalse);
      expect(off.copyWith(placeCallsDirectly: true), const AssistantSettings());
    });

    test('the video call microphone is on unless the person turned it off', () {
      expect(const AssistantSettings().videoCallMic, isTrue);
      final off = const AssistantSettings().copyWith(videoCallMic: false);
      expect(off.videoCallMic, isFalse);
      expect(off, isNot(const AssistantSettings()));
      expect(off.hashCode, isNot(const AssistantSettings().hashCode));
      expect(off.copyWith(captions: false).videoCallMic, isFalse);
      expect(off.copyWith(videoCallMic: true), const AssistantSettings());
    });

    test('copy and compare the choices', () {
      const on = AssistantSettings();
      final off = on.copyWith(spokenReplies: false);
      expect(off.spokenReplies, isFalse);
      expect(off.captions, on.captions);
      expect(off, isNot(on));
      expect(off.hashCode, isNot(on.hashCode));
      expect(off.copyWith(spokenReplies: true), on);
      expect(on.copyWith(captions: false).spokenReplies, isTrue);
    });
  });

  group('PrefsAssistantStorage', () {
    test('starts with every switch on', () async {
      final s = (await _storage()).readSettings();
      expect(s.spokenReplies, isTrue);
      expect(s.captions, isTrue);
      expect(s.voiceName, isNull);
    });

    test('direct calls start on and the choice is kept', () async {
      final prefs = await _storage();
      expect(prefs.readSettings().placeCallsDirectly, isTrue);
      await prefs.writeSettings(
        const AssistantSettings(placeCallsDirectly: false),
      );
      expect(prefs.readSettings().placeCallsDirectly, isFalse);
      final raw = await SharedPreferences.getInstance();
      expect(raw.getBool(AssistantKeys.placeCallsDirectly), isFalse);
      await prefs.writeSettings(const AssistantSettings());
      expect(prefs.readSettings().placeCallsDirectly, isTrue);
    });

    test(
      'an install from before direct calls were the default gets them',
      () async {
        // The old default was written as off by any Settings change, so an off
        // from before the change cannot be told from a choice: it is on once.
        final prefs = await _storage({
          AssistantKeys.placeCallsDirectly: false,
          AssistantKeys.captions: false,
        });
        expect(prefs.readSettings().placeCallsDirectly, isTrue);
        expect(prefs.readSettings().captions, isFalse);
      },
    );

    test('turning it off after the upgrade is kept for good', () async {
      final prefs = await _storage({AssistantKeys.placeCallsDirectly: false});
      await prefs.writeSettings(
        prefs.readSettings().copyWith(placeCallsDirectly: false),
      );
      expect(prefs.readSettings().placeCallsDirectly, isFalse);
      // A later unrelated change does not turn it back on.
      await prefs.writeSettings(
        prefs.readSettings().copyWith(spokenReplies: false),
      );
      expect(prefs.readSettings().placeCallsDirectly, isFalse);
    });

    test('an on that was stored is kept', () async {
      final prefs = await _storage({
        AssistantKeys.placeCallsDirectly: true,
        AssistantKeys.directCallsDefault: true,
      });
      expect(prefs.readSettings().placeCallsDirectly, isTrue);
    });

    test(
      'the Phone permission is explained once, and that is remembered',
      () async {
        final prefs = await _storage();
        expect(prefs.readPhoneAsked(), isFalse);
        await prefs.writePhoneAsked();
        expect(prefs.readPhoneAsked(), isTrue);
        final raw = await SharedPreferences.getInstance();
        expect(raw.getBool(AssistantKeys.phoneAsked), isTrue);
      },
    );

    test('the memory storage remembers it too', () async {
      final memory = MemoryAssistantStorage();
      expect(memory.readPhoneAsked(), isFalse);
      await memory.writePhoneAsked();
      expect(memory.readPhoneAsked(), isTrue);
    });

    test(
      'the video call microphone starts on and the choice is kept',
      () async {
        final prefs = await _storage();
        expect(prefs.readSettings().videoCallMic, isTrue);
        await prefs.writeSettings(const AssistantSettings(videoCallMic: false));
        expect(prefs.readSettings().videoCallMic, isFalse);
        final raw = await SharedPreferences.getInstance();
        expect(raw.getBool(AssistantKeys.videoCallMic), isFalse);
        await prefs.writeSettings(const AssistantSettings());
        expect(prefs.readSettings().videoCallMic, isTrue);
      },
    );

    test('the choice survives a restart', () async {
      SharedPreferences.setMockInitialValues({});
      final first = PrefsAssistantStorage(
        await SharedPreferences.getInstance(),
      );
      await first.writeSettings(const AssistantSettings(videoCallMic: false));
      final second = PrefsAssistantStorage(
        await SharedPreferences.getInstance(),
      );
      expect(second.readSettings().videoCallMic, isFalse);
    });

    test(
      'a video call microphone value that is not a bool reads as on',
      () async {
        final prefs = await _storage({AssistantKeys.videoCallMic: 'no'});
        expect(prefs.readSettings().videoCallMic, isTrue);
      },
    );

    test('something that is not a bool is read as the default', () async {
      final prefs = await _storage({
        AssistantKeys.placeCallsDirectly: 'no',
        AssistantKeys.directCallsDefault: true,
      });
      expect(prefs.readSettings().placeCallsDirectly, isTrue);
    });

    test('round trips every choice together', () async {
      final prefs = await _storage();
      const saved = AssistantSettings(
        spokenReplies: false,
        captions: false,
        placeCallsDirectly: false,
        videoCallMic: false,
        voiceName: 'en-us-x-iom-local',
        voiceLocale: 'en-US',
      );
      await prefs.writeSettings(saved);
      expect(prefs.readSettings(), saved);
    });

    test('reads a launch from before the choice existed as on', () async {
      final prefs = await _storage({AssistantKeys.spokenReplies: false});
      final s = prefs.readSettings();
      expect(s.spokenReplies, isFalse);
      expect(s.captions, isTrue);
    });

    test('reads something that is not a bool as on', () async {
      final prefs = await _storage({AssistantKeys.captions: 'no'});
      expect(prefs.readSettings().captions, isTrue);
    });

    test(
      'the retired close-after-music key is ignored, and not written',
      () async {
        final prefs = await _storage({'assistant.close_after_music': false});
        expect(prefs.readSettings(), const AssistantSettings());
        await prefs.writeSettings(const AssistantSettings(captions: false));
        final raw = await SharedPreferences.getInstance();
        expect(raw.getBool('assistant.close_after_music'), isFalse);
      },
    );
  });

  test('MemoryAssistantStorage keeps the choice for the launch', () async {
    final storage = MemoryAssistantStorage();
    expect(storage.readSettings().spokenReplies, isTrue);
    await storage.writeSettings(const AssistantSettings(spokenReplies: false));
    expect(storage.readSettings().spokenReplies, isFalse);
  });
}
