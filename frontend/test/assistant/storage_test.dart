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

    test('place calls directly is off unless the person turned it on', () {
      expect(const AssistantSettings().placeCallsDirectly, isFalse);
      final on = const AssistantSettings().copyWith(placeCallsDirectly: true);
      expect(on.placeCallsDirectly, isTrue);
      expect(on, isNot(const AssistantSettings()));
      expect(on.hashCode, isNot(const AssistantSettings().hashCode));
      expect(on.copyWith(spokenReplies: false).placeCallsDirectly, isTrue);
      expect(on.copyWith(placeCallsDirectly: false), const AssistantSettings());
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

    test('direct calls start off and round trip', () async {
      final prefs = await _storage();
      expect(prefs.readSettings().placeCallsDirectly, isFalse);
      await prefs.writeSettings(
        const AssistantSettings(placeCallsDirectly: true),
      );
      expect(prefs.readSettings().placeCallsDirectly, isTrue);
      final raw = await SharedPreferences.getInstance();
      expect(raw.getBool(AssistantKeys.placeCallsDirectly), isTrue);
      await prefs.writeSettings(const AssistantSettings());
      expect(prefs.readSettings().placeCallsDirectly, isFalse);
    });

    test('something that is not a bool is read as off', () async {
      final prefs = await _storage({AssistantKeys.placeCallsDirectly: 'yes'});
      expect(prefs.readSettings().placeCallsDirectly, isFalse);
    });

    test('round trips every choice together', () async {
      final prefs = await _storage();
      const saved = AssistantSettings(
        spokenReplies: false,
        captions: false,
        placeCallsDirectly: true,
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
