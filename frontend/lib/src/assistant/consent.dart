import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/status.dart';

enum ConsentPhase {
  /// Not looked at yet.
  unknown,

  /// The screen is up, with the server's text.
  needed,

  /// Agreed to, now or on an earlier launch.
  accepted,

  /// The first use could not get the text.
  failed,
}

class ConsentState {
  const ConsentState({
    this.phase = ConsentPhase.unknown,
    this.consent,
    this.error,
  });

  final ConsentPhase phase;
  final AssistantConsent? consent;
  final String? error;
}

final assistantConsentProvider =
    NotifierProvider<ConsentController, ConsentState>(ConsentController.new);

/// Whether the person has agreed to what the assistant sends. The screen
/// shows once: what was agreed to is kept for the account on this phone, and
/// the screen comes back only if the server changes its text.
class ConsentController extends Notifier<ConsentState> {
  bool _disposed = false;

  @override
  ConsentState build() {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    ref.watch(assistantScopeProvider);
    Future.microtask(check);
    final accepted = ref
        .read(assistantStorageProvider)
        .readConsent(ref.read(assistantScopeProvider));
    // An earlier yes is trusted until the server says its text changed, so
    // the assistant opens without waiting for the network.
    return ConsentState(
      phase: accepted == null ? ConsentPhase.unknown : ConsentPhase.accepted,
    );
  }

  /// Compares what was accepted with the server's text.
  Future<void> check() async {
    final scope = ref.read(assistantScopeProvider);
    final accepted = ref.read(assistantStorageProvider).readConsent(scope);
    try {
      final consent = await ref.read(assistantBackendProvider).consent();
      if (_disposed) return;
      state = needsConsent(accepted: accepted, current: consent.version)
          ? ConsentState(phase: ConsentPhase.needed, consent: consent)
          : ConsentState(phase: ConsentPhase.accepted, consent: consent);
    } on Object catch (e) {
      if (_disposed) return;
      // With an earlier yes there is nothing to show; the text could not be
      // compared, so the yes stands.
      if (accepted != null) return;
      state = ConsentState(phase: ConsentPhase.failed, error: describeError(e));
    }
  }

  /// The person agreed. Remembered for this account.
  Future<void> accept() async {
    final consent = state.consent;
    if (consent == null) return;
    await ref
        .read(assistantStorageProvider)
        .writeConsent(ref.read(assistantScopeProvider), consent.version);
    if (_disposed) return;
    state = ConsentState(phase: ConsentPhase.accepted, consent: consent);
  }
}
