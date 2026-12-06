import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The assistant choices in Settings.
@immutable
class AssistantSettings {
  const AssistantSettings({
    this.spokenReplies = true,
    this.captions = true,
    this.voiceName,
    this.voiceLocale,
    this.placeCallsDirectly = false,
    this.videoCallMic = true,
  });

  /// Voice mode speaks the reply.
  final bool spokenReplies;

  /// Words under the orb.
  final bool captions;

  /// The phone voice chosen in Settings; null is the phone's own default.
  final String? voiceName;
  final String? voiceLocale;

  /// A call to a contact is placed at once, with no phone app, once the
  /// person says yes. Off unless they turn it on, which asks for the Phone
  /// permission. This is only a switch: no name or number is kept with it.
  final bool placeCallsDirectly;

  /// Speech is heard through the phone's video call microphone, which picks
  /// up a voice from further away. On unless the person turns it off, for a
  /// phone whose recognizer handles it badly. Only a switch: no audio is kept.
  final bool videoCallMic;

  AssistantSettings copyWith({
    bool? spokenReplies,
    bool? captions,
    String? voiceName,
    String? voiceLocale,
    bool? placeCallsDirectly,
    bool? videoCallMic,
    bool clearVoice = false,
  }) => AssistantSettings(
    spokenReplies: spokenReplies ?? this.spokenReplies,
    captions: captions ?? this.captions,
    voiceName: clearVoice ? null : voiceName ?? this.voiceName,
    voiceLocale: clearVoice ? null : voiceLocale ?? this.voiceLocale,
    placeCallsDirectly: placeCallsDirectly ?? this.placeCallsDirectly,
    videoCallMic: videoCallMic ?? this.videoCallMic,
  );

  @override
  bool operator ==(Object other) =>
      other is AssistantSettings &&
      other.spokenReplies == spokenReplies &&
      other.captions == captions &&
      other.voiceName == voiceName &&
      other.voiceLocale == voiceLocale &&
      other.placeCallsDirectly == placeCallsDirectly &&
      other.videoCallMic == videoCallMic;

  @override
  int get hashCode => Object.hash(
    spokenReplies,
    captions,
    voiceName,
    voiceLocale,
    placeCallsDirectly,
    videoCallMic,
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
  static const voiceName = 'assistant.voice_name';
  static const voiceLocale = 'assistant.voice_locale';
  static const placeCallsDirectly = 'assistant.place_calls_directly';
  static const videoCallMic = 'assistant.video_call_mic';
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
    final name = _prefs.get(AssistantKeys.voiceName);
    final locale = _prefs.get(AssistantKeys.voiceLocale);
    final direct = _prefs.get(AssistantKeys.placeCallsDirectly);
    final callMic = _prefs.get(AssistantKeys.videoCallMic);
    return AssistantSettings(
      spokenReplies: spoken is bool ? spoken : d.spokenReplies,
      captions: captions is bool ? captions : d.captions,
      voiceName: name is String && name.isNotEmpty ? name : null,
      voiceLocale: locale is String && locale.isNotEmpty ? locale : null,
      placeCallsDirectly: direct is bool ? direct : d.placeCallsDirectly,
      videoCallMic: callMic is bool ? callMic : d.videoCallMic,
    );
  }

  @override
  Future<void> writeSettings(AssistantSettings s) async {
    await Future.wait([
      _prefs.setBool(AssistantKeys.spokenReplies, s.spokenReplies),
      _prefs.setBool(AssistantKeys.captions, s.captions),
      _prefs.setBool(AssistantKeys.placeCallsDirectly, s.placeCallsDirectly),
      _prefs.setBool(AssistantKeys.videoCallMic, s.videoCallMic),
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
