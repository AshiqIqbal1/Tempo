import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/audio/eq_store.dart';
import 'package:frontend/src/audio/handler.dart';
import 'package:frontend/src/models/track.dart';
import 'package:frontend/src/services/service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> trackJson(
  int id, {
  String? title,
  String artist = 'Artist',
  String album = 'Album',
}) => {
  'id': id,
  'title': title ?? 'Track $id',
  'artist': artist,
  'album': album,
  'path': '/m/$id.mp3',
  'year': 2020,
  'duration': 180.0,
};

TrackModel track(
  int id, {
  String? title,
  String artist = 'Artist',
  String album = 'Album',
}) => TrackModel.fromJson(
  trackJson(id, title: title, artist: artist, album: album),
);

http.Response jsonResponse(Object body, [int status = 200]) =>
    http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

/// Audio handler double: records what the UI asks for and never touches
/// platform playback.
class FakeHandler extends TempoAudioHandler {
  FakeHandler() : super(eqStore: FakeEqStore());

  final List<List<TrackModel>> loaded = [];
  final List<int> loadedIndex = [];
  int stops = 0;
  Completer<void>? loadGate;
  TrackModel? fakeCurrent;
  List<QueueEntry> fakeUpcoming = [];

  @override
  Future<void> loadQueue(List<TrackModel> tracks, int initialIndex) async {
    if (loadGate != null) await loadGate!.future;
    loaded.add(List.of(tracks));
    loadedIndex.add(initialIndex);
  }

  @override
  Future<void> stop() async => stops++;

  @override
  TrackModel? get currentTrack => fakeCurrent;

  @override
  List<QueueEntry> get upcomingEntries => fakeUpcoming;

  @override
  int? get currentIndex => 0;
}

class FakeEqStore extends EqStore {
  FakeEqStore([this.stored = const EqSettings()]);
  EqSettings stored;
  int saves = 0;

  @override
  Future<EqSettings> load() async => stored;

  @override
  Future<void> save(EqSettings settings) async {
    saves++;
    stored = settings;
  }
}

/// Runs a widget test with every `package:http` call routed to [handler].
void clientTestWidgets(
  String name,
  Future<void> Function(WidgetTester tester) body, {
  required Future<http.Response> Function(http.Request request) handler,
}) {
  testWidgets(name, (tester) {
    return http.runWithClient(() => body(tester), () => MockClient(handler));
  });
}

Widget host(Widget child, {required FakeHandler handler, FakeEqStore? eq}) {
  return ProviderScope(
    overrides: [
      audioHandlerProvider.overrideWithValue(handler),
      if (eq != null) eqStoreProvider.overrideWithValue(eq),
    ],
    child: MaterialApp(home: child),
  );
}
