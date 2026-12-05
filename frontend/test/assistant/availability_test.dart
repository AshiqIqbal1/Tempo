import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/storage.dart';

import 'support.dart';

ProviderContainer _container(
  FakeAssistantBackend backend,
  AssistantStorage storage, {
  String scope = 'srv|ana',
}) {
  final c = ProviderContainer(
    overrides: [
      assistantBackendProvider.overrideWithValue(backend),
      assistantStorageProvider.overrideWithValue(storage),
      assistantScopeProvider.overrideWithValue(scope),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

Future<AssistantAvailability> _settled(ProviderContainer c) async {
  c.listen(assistantAvailabilityProvider, (_, _) {});
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  return c.read(assistantAvailabilityProvider);
}

void main() {
  test('the tab is hidden until the server says the assistant is on', () async {
    final backend = FakeAssistantBackend()..statusResult = onStatus();
    final c = _container(backend, MemoryAssistantStorage());
    c.listen(assistantAvailabilityProvider, (_, _) {});
    expect(c.read(assistantAvailabilityProvider).visible, isFalse);
    expect(c.read(assistantAvailabilityProvider).loaded, isFalse);
    final a = await _settled(c);
    expect(a.visible, isTrue);
    expect(a.loaded, isTrue);
    expect(a.status!.isOn, isTrue);
  });

  test(
    'the tab stays hidden when the assistant is off or not set up',
    () async {
      final backend = FakeAssistantBackend()..statusResult = offStatus;
      final a = await _settled(_container(backend, MemoryAssistantStorage()));
      expect(a.visible, isFalse);
      expect(a.loaded, isTrue);
    },
  );

  test('a server without the assistant hides the tab', () async {
    final backend = FakeAssistantBackend()
      ..statusResult = const HttpStatusException(404);
    final a = await _settled(_container(backend, MemoryAssistantStorage()));
    expect(a.visible, isFalse);
  });

  test(
    'a used up day keeps the tab, with the status for the reset time',
    () async {
      final reset = DateTime.utc(2026, 12, 5, 8);
      final backend = FakeAssistantBackend()
        ..statusResult = onStatus(health: 'quota_exhausted', resetAt: reset);
      final a = await _settled(_container(backend, MemoryAssistantStorage()));
      expect(a.visible, isTrue);
      expect(a.status!.quotaExhausted, isTrue);
      expect(a.status!.resetAt, reset);
    },
  );

  test('what the server said is kept for the next launch', () async {
    final storage = MemoryAssistantStorage();
    await _settled(_container(FakeAssistantBackend(), storage));
    expect(storage.readAvailable('srv|ana'), isTrue);

    // Next launch, offline: the tab is there at once and stays.
    final offline = FakeAssistantBackend()
      ..statusResult = NetworkException(Uri.parse('http://x'));
    final c = _container(offline, storage);
    c.listen(assistantAvailabilityProvider, (_, _) {});
    expect(
      c.read(assistantAvailabilityProvider).visible,
      isTrue,
      reason: 'from the saved answer, before the server is asked',
    );
    final a = await _settled(c);
    expect(a.visible, isTrue);
    expect(a.loaded, isTrue);
  });

  test('a first launch with no server to reach shows no tab', () async {
    final offline = FakeAssistantBackend()
      ..statusResult = NetworkException(Uri.parse('http://x'));
    final a = await _settled(_container(offline, MemoryAssistantStorage()));
    expect(a.visible, isFalse);
  });

  test('an assistant switched off later takes the tab away', () async {
    final storage = MemoryAssistantStorage();
    await _settled(_container(FakeAssistantBackend(), storage));
    final off = FakeAssistantBackend()..statusResult = offStatus;
    final a = await _settled(_container(off, storage));
    expect(a.visible, isFalse);
    expect(storage.readAvailable('srv|ana'), isFalse);
  });

  test('another account does not inherit the answer', () async {
    final storage = MemoryAssistantStorage();
    await _settled(_container(FakeAssistantBackend(), storage));
    final other = _container(
      FakeAssistantBackend()
        ..statusResult = NetworkException(Uri.parse('http://x')),
      storage,
      scope: 'srv|bo',
    );
    other.listen(assistantAvailabilityProvider, (_, _) {});
    expect(other.read(assistantAvailabilityProvider).visible, isFalse);
  });

  test('refresh asks the server again', () async {
    final backend = FakeAssistantBackend()..statusResult = offStatus;
    final c = _container(backend, MemoryAssistantStorage());
    expect((await _settled(c)).visible, isFalse);
    backend.statusResult = onStatus();
    await c.read(assistantAvailabilityProvider.notifier).refresh();
    expect(c.read(assistantAvailabilityProvider).visible, isTrue);
    expect(backend.statusCalls, 2);
  });
}
