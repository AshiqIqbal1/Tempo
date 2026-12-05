import 'package:tempo/src/assistant/speech.dart';

/// What a person reads for one phone voice: the engine's own names (such as
/// `en-us-x-iob-local`) say nothing to them.
class VoiceLabel {
  const VoiceLabel({
    required this.voice,
    required this.title,
    required this.description,
    required this.needsNetwork,
  });

  final SpeechVoice voice;

  /// Such as `English (US), voice 2`.
  final String title;

  /// `higher quality` or `standard`.
  final String description;

  /// True when the voice needs a connection, false when it speaks offline,
  /// null when nothing says.
  final bool? needsNetwork;
}

/// Labels for [voices], in the same order. The voice number counts the voices
/// of the same locale in that order, starting at 1.
List<VoiceLabel> voiceLabels(List<SpeechVoice> voices) {
  final counts = <String, int>{};
  return [
    for (final voice in voices)
      _label(
        voice,
        counts.update(_key(voice.locale), (n) => n + 1, ifAbsent: () => 1),
      ),
  ];
}

VoiceLabel _label(SpeechVoice voice, int number) {
  final place = _Locale.parse(voice.locale);
  final quality = voice.quality?.toLowerCase();
  return VoiceLabel(
    voice: voice,
    title: place == null ? 'Voice $number' : '${place.name}, voice $number',
    description: quality == 'high' || quality == 'very high'
        ? 'higher quality'
        : 'standard',
    needsNetwork:
        voice.networkRequired ??
        (voice.name.endsWith('-network')
            ? true
            : voice.name.endsWith('-local')
            ? false
            : null),
  );
}

/// The same locale however the engine spells it: `en-US`, `en_US`, `en-us`.
String _key(String locale) {
  final place = _Locale.parse(locale);
  return place == null ? '' : '${place.language}-${place.region ?? ''}';
}

class _Locale {
  const _Locale(this.language, this.region, this.raw);

  final String language;
  final String? region;
  final String raw;

  /// Null for an empty locale.
  static _Locale? parse(String locale) {
    final raw = locale.trim();
    if (raw.isEmpty) return null;
    final parts = raw.split(RegExp('[-_]'));
    final language = parts.first.toLowerCase();
    // A region is two letters or three digits, and is the last part; a script
    // such as Hans in zh-Hans-CN sits between and is left out.
    final last = parts.length > 1 ? parts.last : null;
    final region =
        last != null && RegExp(r'^([A-Za-z]{2}|\d{3})$').hasMatch(last)
        ? last.toUpperCase()
        : null;
    return _Locale(language, region, raw);
  }

  /// `English (US)`, or the locale as it came when the language is not one of
  /// the common ones.
  String get name {
    final known = _languages[language];
    if (known == null) return raw;
    if (region == null) return known;
    return '$known (${region == 'GB' ? 'UK' : region})';
  }
}

const _languages = {
  'en': 'English',
  'es': 'Spanish',
  'fr': 'French',
  'de': 'German',
  'it': 'Italian',
  'pt': 'Portuguese',
  'nl': 'Dutch',
  'ja': 'Japanese',
  'ko': 'Korean',
  'zh': 'Chinese',
  'hi': 'Hindi',
  'ar': 'Arabic',
  'ru': 'Russian',
  'tr': 'Turkish',
  'pl': 'Polish',
  'sv': 'Swedish',
  'da': 'Danish',
  'nb': 'Norwegian',
  'no': 'Norwegian',
  'fi': 'Finnish',
  'id': 'Indonesian',
  'th': 'Thai',
  'vi': 'Vietnamese',
  'uk': 'Ukrainian',
  'cs': 'Czech',
  'el': 'Greek',
  'he': 'Hebrew',
  'hu': 'Hungarian',
  'ro': 'Romanian',
};
