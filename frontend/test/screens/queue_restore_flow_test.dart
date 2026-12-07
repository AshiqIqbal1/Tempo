import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/audio/queue_providers.dart';
import 'package:tempo/src/audio/queue_store.dart';
import 'package:tempo/src/audio/stream_quality.dart';
import 'package:tempo/src/audio/stream_quality_providers.dart';
import 'package:tempo/src/models/track.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:flutter/material.dart';
import 'package:tempo/main.dart' show ServerGate;
import 'package:tempo/src/widgets/nav_bar.dart';

import '../support/fakes.dart';
import '../support/screen_harness.dart' show settleScreen;

const _server = 'http://tempo.test:8081';
const _scope = '$_server|alice';

/// The audio handler as the shell sees it, with the parts the queue keeper
/// reads.
class _QueueHandler extends FakeAudioHandler {
  final List<TrackModel> restored = [];
  int restoredIndex = -1;
  Duration restoredPosition = Duration.zero;
  StreamQuality quality = StreamQuality.low;
  StreamQuality? restoredQuality;

  @override
  void setStreamQuality(StreamQuality quality) => this.quality = quality;

  @override
  Future<void> restoreQueue(
    List<TrackModel> tracks,
    int index,
    Duration position,
  ) async {
    restored.addAll(tracks);
    restoredQuality = quality;
    restoredIndex = index;
    restoredPosition = position;
  }

  @override
  int? get currentIndex => 0;

  @override
  Duration get position => Duration.zero;
}

void main() {
  FakeServer library() => FakeServer()
    ..healthyEmpty()
    ..json('POST', '/api/v1/logout', null, status: 204);

  testWidgets('a relaunch brings the saved queue back, paused', (tester) async {
    final store = MemoryQueueStore();
    await store.write(
      _scope,
      SavedQueue(
        tracks: [
          for (final id in [3, 9, 2]) trackModel(id),
        ],
        index: 2,
        position: const Duration(seconds: 30),
      ),
    );
    final handler = _QueueHandler();
    final server = library();
    await pumpTempo(
      tester,
      server: server,
      savedServerUrl: _server,
      handler: handler,
      overrides: [queueStoreProvider.overrideWithValue(store)],
    );
    await settleScreen(tester);

    expect(handler.restored.map((t) => t.id), [3, 9, 2]);
    expect(handler.restoredIndex, 2);
    expect(server.requestsTo('/tracks'), isEmpty, reason: 'no probing');
    expect(handler.restoredPosition, const Duration(seconds: 30));
    expect(handler.loadedQueues, isEmpty, reason: 'nothing started playing');
    expect(handler.playbackState.value.playing, isFalse);
  });

  testWidgets('a queue restored on Wi-Fi streams the Wi-Fi quality even when '
      'the phone names its network after the app opened', (tester) async {
    final store = MemoryQueueStore();
    await store.write(_scope, SavedQueue(tracks: [trackModel(4)], index: 0));
    final handler = _QueueHandler();
    final network = StreamController<NetworkKind>();
    addTearDown(network.close);
    await pumpTempo(
      tester,
      server: library(),
      savedServerUrl: _server,
      handler: handler,
      overrides: [
        queueStoreProvider.overrideWithValue(store),
        networkKindProvider.overrideWith((ref) => network.stream),
      ],
    );
    await settleScreen(tester);
    expect(handler.restored, isEmpty, reason: 'waits for the network');

    network.add(NetworkKind.wifi);
    await settleScreen(tester);

    expect(handler.restored.map((t) => t.id), [4]);
    // Settings > Streaming quality defaults: Original on Wi-Fi (docs/api.md).
    expect(handler.restoredQuality, StreamQuality.original);
  });

  testWidgets('nothing saved means nothing restored', (tester) async {
    final handler = _QueueHandler();
    final server = library();
    await pumpTempo(
      tester,
      server: server,
      savedServerUrl: _server,
      handler: handler,
      overrides: [queueStoreProvider.overrideWithValue(MemoryQueueStore())],
    );
    await settleScreen(tester);
    expect(handler.restored, isEmpty);
    expect(server.requestsTo('/tracks'), isEmpty);
  });

  testWidgets('signing out forgets the queue', (tester) async {
    final store = MemoryQueueStore();
    await store.write(
      _scope,
      SavedQueue(tracks: [trackModel(1), trackModel(2)], index: 0),
    );
    final handler = _QueueHandler();
    late WidgetRef ref;
    await pumpTempo(
      tester,
      server: library(),
      savedServerUrl: _server,
      handler: handler,
      overrides: [queueStoreProvider.overrideWithValue(store)],
      home: Consumer(
        builder: (context, r, _) {
          ref = r;
          return const ServerGate();
        },
      ),
    );
    await settleScreen(tester);
    expect(find.byType(TempoNavBar), findsOneWidget);
    expect(store.read(_scope), isNotNull);

    await ref.read(authProvider.notifier).signOut();
    await settleScreen(tester);

    expect(find.byKey(const Key('login-username')), findsOneWidget);
    expect(store.read(_scope), isNull);
  });
}
