import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/consent.dart';
import 'package:tempo/src/assistant/handoff.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/views/assistant/assistant_off_view.dart';
import 'package:tempo/src/views/assistant/chat_page.dart';
import 'package:tempo/src/views/assistant/consent_view.dart';
import 'package:tempo/src/widgets/state_view.dart';

/// The Assistant tab. It is always there. When the server has no assistant it
/// says so; when it has one, the consent screen the first time and the chat
/// after.
class AssistantPage extends ConsumerWidget {
  const AssistantPage({
    super.key,
    required this.onUseSearch,
    required this.onLeave,
  });

  /// Goes to Search.
  final VoidCallback onUseSearch;

  /// Goes back to where the person came from, when they turn consent down.
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Whether the assistant is on comes first. The consent route answers 503
    // while it is off, so the consent state is not even looked at until the
    // server has said it is on.
    final availability = ref.watch(assistantAvailabilityProvider);
    if (!availability.visible) {
      // The server has not been asked yet and nothing is remembered: say
      // nothing rather than claim it is off.
      if (!availability.loaded) {
        return const Center(
          child: CircularProgressIndicator(key: Key('assistant-loading')),
        );
      }
      final auth = ref.watch(authProvider);
      return AssistantOffView(
        isAdmin: auth is SignedIn && auth.session.isAdmin,
        onUseSearch: onUseSearch,
      );
    }
    final consent = ref.watch(assistantConsentProvider);
    final controller = ref.read(assistantConsentProvider.notifier);
    switch (consent.phase) {
      case ConsentPhase.accepted:
        return AskHandoff(child: ChatPage(onUseSearch: onUseSearch));
      case ConsentPhase.needed:
        final text = consent.consent;
        if (text == null) break;
        return ConsentView(
          consent: text,
          onAccept: controller.accept,
          onDecline: onLeave,
        );
      case ConsentPhase.failed:
        return SafeArea(
          child: TempoStateView(
            icon: Icons.cloud_off_rounded,
            title: "Couldn't load this",
            body: consent.error,
            actions: [
              FilledButton(
                key: const Key('assistant-consent-retry'),
                onPressed: controller.check,
                child: const Text('Try again'),
              ),
            ],
          ),
        );
      case ConsentPhase.unknown:
        break;
    }
    return const Center(child: CircularProgressIndicator());
  }
}
