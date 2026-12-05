import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/consent.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/status.dart';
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
  c.listen(assistantConsentProvider, (_, _) {});
  return c;
}

Future<ConsentState> _settled(ProviderContainer c) async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  return c.read(assistantConsentProvider);
}

void main() {
  test(
    'the first use shows the server\'s text and nothing is stored',
    () async {
      final backend = FakeAssistantBackend();
      final storage = MemoryAssistantStorage();
      final s = await _settled(_container(backend, storage));
      expect(s.phase, ConsentPhase.needed);
      expect(s.consent!.text, testConsent.text);
      expect(s.consent!.recipient, 'Google');
      expect(storage.readConsent('srv|ana'), isNull);
    },
  );

  test('accepting is stored and the screen is not shown again', () async {
    final storage = MemoryAssistantStorage();
    final c = _container(FakeAssistantBackend(), storage);
    await _settled(c);
    await c.read(assistantConsentProvider.notifier).accept();
    expect(c.read(assistantConsentProvider).phase, ConsentPhase.accepted);
    expect(storage.readConsent('srv|ana'), 1);

    // A later launch, even with no server to reach, goes straight in.
    final offline = FakeAssistantBackend()
      ..consentResult = NetworkException(Uri.parse('http://x'));
    final later = _container(offline, storage);
    expect((await _settled(later)).phase, ConsentPhase.accepted);
  });

  test('declining stores nothing, so it is asked again next time', () async {
    final storage = MemoryAssistantStorage();
    final c = _container(FakeAssistantBackend(), storage);
    await _settled(c);
    // The person leaves without agreeing.
    expect(storage.readConsent('srv|ana'), isNull);
    final again = _container(FakeAssistantBackend(), storage);
    expect((await _settled(again)).phase, ConsentPhase.needed);
  });

  test('a changed text from the server asks again', () async {
    final storage = MemoryAssistantStorage();
    await storage.writeConsent('srv|ana', 1);
    final backend = FakeAssistantBackend()
      ..consentResult = const AssistantConsent(
        version: 2,
        recipient: 'Google',
        text: 'New text.',
        sent: [],
        notSent: [],
      );
    final s = await _settled(_container(backend, storage));
    expect(s.phase, ConsentPhase.needed);
    expect(s.consent!.text, 'New text.');
  });

  test(
    'a first use that cannot fetch the text says so and can retry',
    () async {
      final backend = FakeAssistantBackend()
        ..consentResult = NetworkException(Uri.parse('http://x'));
      final c = _container(backend, MemoryAssistantStorage());
      final s = await _settled(c);
      expect(s.phase, ConsentPhase.failed);
      expect(s.error, isNotEmpty);

      backend.consentResult = testConsent;
      await c.read(assistantConsentProvider.notifier).check();
      expect(c.read(assistantConsentProvider).phase, ConsentPhase.needed);
    },
  );

  test('another account is asked on its own', () async {
    final storage = MemoryAssistantStorage();
    await storage.writeConsent('srv|ana', 1);
    final s = await _settled(
      _container(FakeAssistantBackend(), storage, scope: 'srv|bo'),
    );
    expect(s.phase, ConsentPhase.needed);
  });
}
