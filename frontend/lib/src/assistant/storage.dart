import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The assistant choices in Settings.
@immutable
class AssistantSettings {
  const AssistantSettings({
    this.spokenReplies = true,
    this.captions = true,
    this.closeAfterMusic = true,
    this.voiceName,
    this.voiceLocale,
  });

  /// Voice mode speaks the reply.
  final bool spokenReplies;

  /// Words under the orb.
  final bool captions;

  /// Voice mode closes by itself shortly after music starts. Off, it waits,
  /// paused with the microphone shut, until the orb is tapped.
  final bool closeAfterMusic;

  /// The phone voice chosen in Settings; null is the phone's own default.
  final String? voiceName;
  final String? voiceLocale;

  AssistantSettings copyWith({
    bool? spokenReplies,
    bool? captions,
    bool? closeAfterMusic,
    String? voiceName,
    String? voiceLocale,
    bool clearVoice = false,
  }) => AssistantSettings(
    spokenReplies: spokenReplies ?? this.spokenReplies,
    captions: captions ?? this.captions,
    closeAfterMusic: closeAfterMusic ?? this.closeAfterMusic,
    voiceName: clearVoice ? null : voiceName ?? this.voiceName,
    voiceLocale: clearVoice ? null : voiceLocale ?? this.voiceLocale,
  );

  @override
  bool operator ==(Object other) =>
      other is AssistantSettings &&
      other.spokenReplies == spokenReplies &&
      other.captions == captions &&
      other.closeAfterMusic == closeAfterMusic &&
      other.voiceName == voiceName &&
      other.voiceLocale == voiceLocale;

  @override
  int get hashCode => Object.hash(
    spokenReplies,
    captions,
    closeAfterMusic,
    voiceName,
    voiceLocale,
  );
}

/// What the assistant keeps on the phone: whether the tab showed last time,
/// the consent that was accepted, and the Settings choices. A "scope" is
/// `server|username`, so another account does not inherit the answer.
abstract class AssistantStorage {
  bool? readAvailable(String scope);
  Future<void> writeAvailable(String scope, bool available);

  /// The consent version accepted in [scope], or null.
  int? readConsent(String scope);
  Future<void> writeConsent(String scope, int version);

  AssistantSettings readSettings();
  Future<void> writeSettings(AssistantSettings settings);
}

abstract final class AssistantKeys {
  static String available(String scope) => 'assistant.available.$scope';
  static String consent(String scope) => 'assistant.consent.$scope';
  static const spokenReplies = 'assistant.spoken_replies';
  static const captions = 'assistant.captions';
  static const closeAfterMusic = 'assistant.close_after_music';
  static const voiceName = 'assistant.voice_name';
  static const voiceLocale = 'assistant.voice_locale';
}

class PrefsAssistantStorage implements AssistantStorage {
  PrefsAssistantStorage(this._prefs);

  final SharedPreferences _prefs;

  @override
  bool? readAvailable(String scope) {
    final v = _prefs.get(AssistantKeys.available(scope));
    return v is bool ? v : null;
  }

  @override
  Future<void> writeAvailable(String scope, bool available) =>
      _prefs.setBool(AssistantKeys.available(scope), available);

  @override
  int? readConsent(String scope) {
    final v = _prefs.get(AssistantKeys.consent(scope));
    return v is int ? v : null;
  }

  @override
  Future<void> writeConsent(String scope, int version) =>
      _prefs.setInt(AssistantKeys.consent(scope), version);

  @override
  AssistantSettings readSettings() {
    const d = AssistantSettings();
    final spoken = _prefs.get(AssistantKeys.spokenReplies);
    final captions = _prefs.get(AssistantKeys.captions);
    final closeAfterMusic = _prefs.get(AssistantKeys.closeAfterMusic);
    final name = _prefs.get(AssistantKeys.voiceName);
    final locale = _prefs.get(AssistantKeys.voiceLocale);
    return AssistantSettings(
      spokenReplies: spoken is bool ? spoken : d.spokenReplies,
      captions: captions is bool ? captions : d.captions,
      closeAfterMusic: closeAfterMusic is bool
          ? closeAfterMusic
          : d.closeAfterMusic,
      voiceName: name is String && name.isNotEmpty ? name : null,
      voiceLocale: locale is String && locale.isNotEmpty ? locale : null,
    );
  }

  @override
  Future<void> writeSettings(AssistantSettings s) async {
    await Future.wait([
      _prefs.setBool(AssistantKeys.spokenReplies, s.spokenReplies),
      _prefs.setBool(AssistantKeys.captions, s.captions),
      _prefs.setBool(AssistantKeys.closeAfterMusic, s.closeAfterMusic),
      s.voiceName == null
          ? _prefs.remove(AssistantKeys.voiceName)
          : _prefs.setString(AssistantKeys.voiceName, s.voiceName!),
      s.voiceLocale == null
          ? _prefs.remove(AssistantKeys.voiceLocale)
          : _prefs.setString(AssistantKeys.voiceLocale, s.voiceLocale!),
    ]);
  }
}

/// Keeps nothing between launches: the default, and what tests use.
class MemoryAssistantStorage implements AssistantStorage {
  final Map<String, bool> _available = {};
  final Map<String, int> _consent = {};
  AssistantSettings _settings = const AssistantSettings();

  @override
  bool? readAvailable(String scope) => _available[scope];

  @override
  Future<void> writeAvailable(String scope, bool available) async =>
      _available[scope] = available;

  @override
  int? readConsent(String scope) => _consent[scope];

  @override
  Future<void> writeConsent(String scope, int version) async =>
      _consent[scope] = version;

  @override
  AssistantSettings readSettings() => _settings;

  @override
  Future<void> writeSettings(AssistantSettings settings) async =>
      _settings = settings;
}
