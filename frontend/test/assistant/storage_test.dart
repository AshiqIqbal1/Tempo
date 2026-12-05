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
    test('close voice mode after music unless told not to', () {
      expect(const AssistantSettings().closeAfterMusic, isTrue);
    });

    test('copy and compare the close-after-music choice', () {
      const on = AssistantSettings();
      final off = on.copyWith(closeAfterMusic: false);
      expect(off.closeAfterMusic, isFalse);
      expect(off.spokenReplies, on.spokenReplies);
      expect(off, isNot(on));
      expect(off.hashCode, isNot(on.hashCode));
      expect(off.copyWith(closeAfterMusic: true), on);
      expect(on.copyWith(captions: false).closeAfterMusic, isTrue);
    });
  });

  group('PrefsAssistantStorage', () {
    test('starts with every switch on', () async {
      final s = (await _storage()).readSettings();
      expect(s.spokenReplies, isTrue);
      expect(s.captions, isTrue);
      expect(s.closeAfterMusic, isTrue);
      expect(s.voiceName, isNull);
    });

    test('keeps the close-after-music choice under its own key', () async {
      expect(AssistantKeys.closeAfterMusic, 'assistant.close_after_music');
      final prefs = await _storage();
      await prefs.writeSettings(
        const AssistantSettings(closeAfterMusic: false),
      );
      expect(prefs.readSettings().closeAfterMusic, isFalse);
      final raw = await SharedPreferences.getInstance();
      expect(raw.getBool('assistant.close_after_music'), isFalse);

      await prefs.writeSettings(const AssistantSettings());
      expect(prefs.readSettings().closeAfterMusic, isTrue);
      expect(raw.getBool('assistant.close_after_music'), isTrue);
    });

    test('round trips every choice together', () async {
      final prefs = await _storage();
      const saved = AssistantSettings(
        spokenReplies: false,
        captions: false,
        closeAfterMusic: false,
        voiceName: 'en-us-x-iom-local',
        voiceLocale: 'en-US',
      );
      await prefs.writeSettings(saved);
      expect(prefs.readSettings(), saved);
    });

    test('reads a launch from before the choice existed as on', () async {
      final prefs = await _storage({
        AssistantKeys.spokenReplies: false,
        AssistantKeys.captions: false,
      });
      final s = prefs.readSettings();
      expect(s.spokenReplies, isFalse);
      expect(s.captions, isFalse);
      expect(s.closeAfterMusic, isTrue);
    });

    test('reads something that is not a bool as on', () async {
      final prefs = await _storage({AssistantKeys.closeAfterMusic: 'no'});
      expect(prefs.readSettings().closeAfterMusic, isTrue);
    });
  });

  test('MemoryAssistantStorage keeps the choice for the launch', () async {
    final storage = MemoryAssistantStorage();
    expect(storage.readSettings().closeAfterMusic, isTrue);
    await storage.writeSettings(
      const AssistantSettings(closeAfterMusic: false),
    );
    expect(storage.readSettings().closeAfterMusic, isFalse);
  });
}
