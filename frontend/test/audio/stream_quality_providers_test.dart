import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/audio/stream_quality.dart';
import 'package:frontend/src/audio/stream_quality_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// C5: the quality in force comes from the saved choices and the network
/// the phone is on, and changes with the network.
ProviderContainer _container({
  StreamingStorage? storage,
  Stream<NetworkKind>? network,
}) {
  final c = ProviderContainer(
    overrides: [
      streamingStorageProvider.overrideWithValue(
        storage ?? MemoryStreamingStorage(),
      ),
      networkKindProvider.overrideWith(
        (ref) => network ?? Stream.value(NetworkKind.wifi),
      ),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

void main() {
  group('the quality in force', () {
    test('on Wi-Fi, the Wi-Fi quality (Original by default)', () async {
      final c = _container(network: Stream.value(NetworkKind.wifi));
      await c.read(networkKindProvider.future);
      expect(c.read(effectiveStreamQualityProvider), StreamQuality.original);
    });

    test('on mobile data, the mobile quality (Medium by default)', () async {
      final c = _container(network: Stream.value(NetworkKind.mobile));
      await c.read(networkKindProvider.future);
      expect(c.read(effectiveStreamQualityProvider), StreamQuality.medium);
    });

    test(
      'before the phone has reported its network it is the mobile quality',
      () {
        final c = _container(network: const Stream.empty());
        expect(c.read(effectiveStreamQualityProvider), StreamQuality.medium);
      },
    );

    test('offline it is the mobile quality', () async {
      final c = _container(network: Stream.value(NetworkKind.unknown));
      await c.read(networkKindProvider.future);
      expect(c.read(effectiveStreamQualityProvider), StreamQuality.medium);
    });

    test('a network change is seen at once', () async {
      final network = StreamController<NetworkKind>();
      addTearDown(network.close);
      final c = _container(network: network.stream);
      final seen = <StreamQuality>[];
      c.listen(
        effectiveStreamQualityProvider,
        (_, q) => seen.add(q),
        fireImmediately: true,
      );

      network.add(NetworkKind.wifi);
      await pumpEventQueue();
      network.add(NetworkKind.mobile);
      await pumpEventQueue();
      network.add(NetworkKind.wifi);
      await pumpEventQueue();

      expect(seen, [
        StreamQuality.medium, // before the first report
        StreamQuality.original,
        StreamQuality.medium,
        StreamQuality.original,
      ]);
    });

    test('changing the mobile quality applies on mobile data', () async {
      final network = StreamController<NetworkKind>();
      addTearDown(network.close);
      final c = _container(network: network.stream);
      c.listen(effectiveStreamQualityProvider, (_, _) {});
      network.add(NetworkKind.mobile);
      await pumpEventQueue();

      await c
          .read(streamingSettingsProvider.notifier)
          .setMobile(StreamQuality.low);
      expect(c.read(effectiveStreamQualityProvider), StreamQuality.low);
    });

    test('changing the mobile quality does not touch Wi-Fi', () async {
      final network = StreamController<NetworkKind>();
      addTearDown(network.close);
      final c = _container(network: network.stream);
      c.listen(effectiveStreamQualityProvider, (_, _) {});
      network.add(NetworkKind.wifi);
      await pumpEventQueue();

      await c
          .read(streamingSettingsProvider.notifier)
          .setMobile(StreamQuality.low);
      expect(c.read(effectiveStreamQualityProvider), StreamQuality.original);
    });
  });

  group('the choices are kept', () {
    test('a choice is read back by the next launch', () async {
      SharedPreferences.setMockInitialValues({});
      final first = _container(
        storage: PrefsStreamingStorage(await SharedPreferences.getInstance()),
      );
      await first
          .read(streamingSettingsProvider.notifier)
          .setWifi(StreamQuality.high);
      await first
          .read(streamingSettingsProvider.notifier)
          .setMobile(StreamQuality.low);
      expect(
        first.read(streamingSettingsProvider),
        const StreamingSettings(
          mobile: StreamQuality.low,
          wifi: StreamQuality.high,
        ),
      );

      final next = _container(
        storage: PrefsStreamingStorage(await SharedPreferences.getInstance()),
      );
      expect(
        next.read(streamingSettingsProvider),
        const StreamingSettings(
          mobile: StreamQuality.low,
          wifi: StreamQuality.high,
        ),
      );
    });

    test('choosing the same quality again saves nothing new', () async {
      final storage = _CountingStorage();
      final c = _container(storage: storage);
      await c
          .read(streamingSettingsProvider.notifier)
          .setMobile(StreamQuality.medium);
      expect(storage.writes, 0);
    });
  });
}

class _CountingStorage extends MemoryStreamingStorage {
  int writes = 0;

  @override
  Future<void> write(StreamingSettings settings) async {
    writes++;
    await super.write(settings);
  }
}
