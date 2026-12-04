import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/audio/stream_quality.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// C5: streaming quality. Mobile data and Wi-Fi each have a quality; the
/// quality is chosen when a queue is built and sent as `?quality=`.
void main() {
  group('the choices', () {
    test('the query values are the ones the server accepts', () {
      expect(StreamQuality.values.map((q) => q.apiValue), [
        'original',
        'high',
        'medium',
        'low',
      ]);
    });

    test('they are named as in the settings', () {
      expect(StreamQuality.original.label, 'Original');
      expect(StreamQuality.high.label, 'High');
      expect(StreamQuality.medium.label, 'Medium');
      expect(StreamQuality.low.label, 'Low');
    });

    test('the Opus bitrate behind each lossy choice', () {
      expect(StreamQuality.high.kbps, 128);
      expect(StreamQuality.medium.kbps, 96);
      expect(StreamQuality.low.kbps, 64);
      expect(StreamQuality.original.kbps, isNull);
    });
  });

  group('defaults (OQ12)', () {
    test('Medium on mobile data, Original on Wi-Fi', () {
      const s = StreamingSettings();
      expect(s.mobile, StreamQuality.medium);
      expect(s.wifi, StreamQuality.original);
    });
  });

  group('which quality a network gets', () {
    const settings = StreamingSettings(
      mobile: StreamQuality.low,
      wifi: StreamQuality.high,
    );

    test('mobile data uses the mobile quality', () {
      expect(qualityFor(settings, NetworkKind.mobile), StreamQuality.low);
    });

    test('Wi-Fi uses the Wi-Fi quality', () {
      expect(qualityFor(settings, NetworkKind.wifi), StreamQuality.high);
    });

    test('no connection or an unknown kind is treated as mobile data', () {
      // Nothing streams offline, but if a queue is built now it must use
      // the data-saving choice, not the Wi-Fi one.
      expect(qualityFor(settings, NetworkKind.unknown), StreamQuality.low);
    });

    test('the default settings on Wi-Fi give Original', () {
      expect(
        qualityFor(const StreamingSettings(), NetworkKind.wifi),
        StreamQuality.original,
      );
    });

    test('the default settings on mobile data give Medium', () {
      expect(
        qualityFor(const StreamingSettings(), NetworkKind.mobile),
        StreamQuality.medium,
      );
    });
  });

  group('reading the connectivity result', () {
    test('Wi-Fi and ethernet are not metered', () {
      expect(networkKindOf([ConnectivityResult.wifi]), NetworkKind.wifi);
      expect(networkKindOf([ConnectivityResult.ethernet]), NetworkKind.wifi);
    });

    test('cellular is mobile data', () {
      expect(networkKindOf([ConnectivityResult.mobile]), NetworkKind.mobile);
    });

    test('Wi-Fi wins when a phone reports both', () {
      expect(
        networkKindOf([ConnectivityResult.mobile, ConnectivityResult.wifi]),
        NetworkKind.wifi,
      );
    });

    test('no result, none, a VPN or Bluetooth alone is unknown', () {
      expect(networkKindOf(const []), NetworkKind.unknown);
      expect(networkKindOf([ConnectivityResult.none]), NetworkKind.unknown);
      expect(networkKindOf([ConnectivityResult.vpn]), NetworkKind.unknown);
      expect(
        networkKindOf([ConnectivityResult.bluetooth]),
        NetworkKind.unknown,
      );
    });
  });

  group('kept between launches', () {
    test('a saved choice is read by the next launch', () async {
      SharedPreferences.setMockInitialValues({});
      final first = PrefsStreamingStorage(
        await SharedPreferences.getInstance(),
      );
      await first.write(
        const StreamingSettings(
          mobile: StreamQuality.low,
          wifi: StreamQuality.medium,
        ),
      );
      final next = PrefsStreamingStorage(await SharedPreferences.getInstance());
      expect(
        next.read(),
        const StreamingSettings(
          mobile: StreamQuality.low,
          wifi: StreamQuality.medium,
        ),
      );
    });

    test('nothing saved gives the OQ12 defaults', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = PrefsStreamingStorage(
        await SharedPreferences.getInstance(),
      );
      expect(storage.read(), const StreamingSettings());
    });

    test('an unknown value falls back for that one field only', () async {
      SharedPreferences.setMockInitialValues({
        StreamingKeys.mobile: 'ultra',
        StreamingKeys.wifi: 'high',
      });
      final storage = PrefsStreamingStorage(
        await SharedPreferences.getInstance(),
      );
      expect(storage.read(), const StreamingSettings(wifi: StreamQuality.high));
    });

    test('a wrongly typed value falls back for that one field only', () async {
      SharedPreferences.setMockInitialValues({StreamingKeys.mobile: 96});
      final storage = PrefsStreamingStorage(
        await SharedPreferences.getInstance(),
      );
      expect(storage.read(), const StreamingSettings());
    });

    test('the memory store keeps what it was written', () async {
      final storage = MemoryStreamingStorage();
      expect(storage.read(), const StreamingSettings());
      const saved = StreamingSettings(mobile: StreamQuality.low);
      await storage.write(saved);
      expect(storage.read(), saved);
    });
  });
}
