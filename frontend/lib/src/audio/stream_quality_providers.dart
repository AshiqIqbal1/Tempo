import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/audio/stream_quality.dart';

/// Where the streaming choices are saved. `main()` overrides this with shared
/// preferences; without an override nothing is kept between launches.
final streamingStorageProvider = Provider<StreamingStorage>(
  (ref) => MemoryStreamingStorage(),
);

/// The Streaming quality choices. Changing one saves it at once.
final streamingSettingsProvider =
    NotifierProvider<StreamingSettingsNotifier, StreamingSettings>(
      StreamingSettingsNotifier.new,
    );

class StreamingSettingsNotifier extends Notifier<StreamingSettings> {
  @override
  StreamingSettings build() => ref.watch(streamingStorageProvider).read();

  Future<void> setMobile(StreamQuality quality) =>
      _set(state.copyWith(mobile: quality));

  Future<void> setWifi(StreamQuality quality) =>
      _set(state.copyWith(wifi: quality));

  Future<void> _set(StreamingSettings next) {
    if (next == state) return Future.value();
    state = next;
    return ref.read(streamingStorageProvider).write(next);
  }
}

final connectivityProvider = Provider<Connectivity>((ref) => Connectivity());

/// The kind of connection the phone is on, now and as it changes. Until the
/// phone has answered, and when it cannot answer, it is [NetworkKind.unknown].
final networkKindProvider = StreamProvider<NetworkKind>((ref) async* {
  final connectivity = ref.watch(connectivityProvider);
  yield networkKindOf(await connectivity.checkConnectivity());
  yield* connectivity.onConnectivityChanged.map(networkKindOf);
});

/// The quality in force right now: the choice for the current connection.
/// A queue takes this value when it is built; changing it does not touch a
/// queue that is already playing.
final effectiveStreamQualityProvider = Provider<StreamQuality>((ref) {
  final settings = ref.watch(streamingSettingsProvider);
  final network =
      ref.watch(networkKindProvider).valueOrNull ?? NetworkKind.unknown;
  return qualityFor(settings, network);
});
