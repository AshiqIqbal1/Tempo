import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A streaming quality (Settings > Streaming quality). [apiValue] is what
/// the server's `quality` query parameter takes.
enum StreamQuality {
  /// The file as it is, never re-encoded.
  original,

  /// Opus 128 kbps.
  high,

  /// Opus 96 kbps.
  medium,

  /// Opus 64 kbps.
  low;

  String get apiValue => name;

  /// The name in Settings.
  String get label => switch (this) {
    original => 'Original',
    high => 'High',
    medium => 'Medium',
    low => 'Low',
  };

  /// The Opus target in kbps, or null for Original.
  int? get kbps => switch (this) {
    original => null,
    high => 128,
    medium => 96,
    low => 64,
  };
}

/// What kind of connection the phone has, as far as streaming cares.
enum NetworkKind {
  /// Wi-Fi or ethernet: not metered.
  wifi,

  /// Cellular: mobile data.
  mobile,

  /// No connection, or a kind that is not known (a VPN alone, Bluetooth
  /// alone). Treated as mobile data so nothing is sent at full quality
  /// over a link that might be metered.
  unknown,
}

/// The two choices: what to stream on mobile data and what on Wi-Fi.
class StreamingSettings {
  const StreamingSettings({
    this.mobile = StreamQuality.medium,
    this.wifi = StreamQuality.original,
  });

  /// Medium on mobile data, to save data (OQ12).
  final StreamQuality mobile;

  /// Original on Wi-Fi, as the files are.
  final StreamQuality wifi;

  StreamingSettings copyWith({StreamQuality? mobile, StreamQuality? wifi}) =>
      StreamingSettings(mobile: mobile ?? this.mobile, wifi: wifi ?? this.wifi);

  @override
  bool operator ==(Object other) =>
      other is StreamingSettings &&
      other.mobile == mobile &&
      other.wifi == wifi;

  @override
  int get hashCode => Object.hash(mobile, wifi);

  @override
  String toString() =>
      'StreamingSettings(mobile: ${mobile.name}, '
      'wifi: ${wifi.name})';
}

/// The quality for a connection: the Wi-Fi choice on Wi-Fi, the mobile
/// choice on mobile data and when the connection is not known.
StreamQuality qualityFor(StreamingSettings settings, NetworkKind network) =>
    switch (network) {
      NetworkKind.wifi => settings.wifi,
      NetworkKind.mobile || NetworkKind.unknown => settings.mobile,
    };

/// Reads the connectivity report. Wi-Fi wins when a phone reports both, and
/// anything without Wi-Fi, ethernet or cellular is [NetworkKind.unknown].
NetworkKind networkKindOf(Iterable<ConnectivityResult> results) {
  if (results.any(
    (r) => r == ConnectivityResult.wifi || r == ConnectivityResult.ethernet,
  )) {
    return NetworkKind.wifi;
  }
  if (results.contains(ConnectivityResult.mobile)) return NetworkKind.mobile;
  return NetworkKind.unknown;
}

/// Shared preferences keys for [StreamingSettings].
abstract final class StreamingKeys {
  static const mobile = 'streaming.mobile_quality';
  static const wifi = 'streaming.wifi_quality';
}

/// Where [StreamingSettings] are kept between launches.
abstract class StreamingStorage {
  StreamingSettings read();
  Future<void> write(StreamingSettings settings);
}

/// Shared preferences. A missing, unknown or wrongly typed value falls back
/// to the default for that one field, so a bad value never resets the other.
class PrefsStreamingStorage implements StreamingStorage {
  PrefsStreamingStorage(this._prefs);

  final SharedPreferences _prefs;

  @override
  StreamingSettings read() {
    const d = StreamingSettings();
    return StreamingSettings(
      mobile: _quality(StreamingKeys.mobile) ?? d.mobile,
      wifi: _quality(StreamingKeys.wifi) ?? d.wifi,
    );
  }

  StreamQuality? _quality(String key) {
    final saved = _prefs.get(key);
    if (saved is! String) return null;
    for (final q in StreamQuality.values) {
      if (q.name == saved) return q;
    }
    return null;
  }

  @override
  Future<void> write(StreamingSettings s) async {
    await Future.wait([
      _prefs.setString(StreamingKeys.mobile, s.mobile.name),
      _prefs.setString(StreamingKeys.wifi, s.wifi.name),
    ]);
  }
}

/// Keeps nothing between launches. The default when no storage is provided,
/// and what tests use.
class MemoryStreamingStorage implements StreamingStorage {
  MemoryStreamingStorage([this._value = const StreamingSettings()]);

  StreamingSettings _value;

  @override
  StreamingSettings read() => _value;

  @override
  Future<void> write(StreamingSettings settings) async => _value = settings;
}
