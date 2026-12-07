import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/auth/session.dart';
import 'package:tempo/src/auth/session_store.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/services/server_config.dart';

/// Whether someone is signed in on this phone.
sealed class AuthState {
  const AuthState();
}

final class SignedIn extends AuthState {
  const SignedIn(this.session, {this.mustEnroll = false});

  final Session session;

  /// The server requires this admin to set up two-step verification before
  /// anything else: the app shows only the setup until it is done.
  final bool mustEnroll;
}

final class SignedOut extends AuthState {
  const SignedOut({this.message});

  /// Why the person is looking at the sign in screen, when it was not their
  /// own doing: the session expired.
  final String? message;
}

/// Where the session is kept. `main()` overrides this with secure storage;
/// without an override nothing outlives the process.
final sessionStoreProvider = Provider<SessionStore>(
  (ref) => MemorySessionStore(),
);

/// The session saved by the last launch, read by `main()` before the first
/// frame so the app opens signed in without a flash of the sign in screen.
final initialSessionProvider = Provider<Session?>((ref) => null);

final authProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);

/// The headers that make a media request (stream, cover, artwork) belong to
/// the signed-in user. Empty while signed out.
final authHeadersProvider = Provider<Map<String, String>>((ref) {
  final state = ref.watch(authProvider);
  return state is SignedIn
      ? {'Authorization': 'Bearer ${state.session.token}'}
      : const {};
});

/// Owns the signed-in session: sign in, sign out, and what happens when the
/// server stops accepting the token.
class AuthController extends Notifier<AuthState> {
  @override
  AuthState build() {
    // A token belongs to the server that issued it. Moving to another server
    // ends the session; the first server a fresh install connects to does not.
    ref.listen<Uri?>(serverUrlProvider, (previous, next) {
      if (previous != null && previous != next) _forget();
    });
    final initial = ref.read(initialSessionProvider);
    return initial == null ? const SignedOut() : SignedIn(initial);
  }

  /// The session token, or null while signed out. API clients read this for
  /// each request.
  String? get token => switch (state) {
    SignedIn(:final session) => session.token,
    SignedOut() => null,
  };

  /// Makes [session] the signed-in one and keeps it for the next launch.
  Future<void> signIn(Session session) async {
    try {
      await ref.read(sessionStoreProvider).write(session);
    } on Object {
      // The session still works for this launch; the next one asks again.
    }
    state = SignedIn(
      session,
      mustEnroll: session.isAdmin && session.enrollmentRequired,
    );
  }

  /// The server answered `mfa_enrollment_required` (a call, or the user in a
  /// sign-in reply): hold the admin on the setup. Only an admin is ever held,
  /// so a member's phone ignores it, and only when [token] is the session's
  /// own, so a late answer to an earlier session's request changes nothing.
  /// Called by every request that fails this way; only the first one does
  /// anything.
  void requireEnrollment(String token) {
    final current = state;
    if (current is! SignedIn || current.mustEnroll) return;
    if (current.session.token != token) return;
    if (!current.session.isAdmin) return;
    state = SignedIn(current.session, mustEnroll: true);
  }

  /// The setup is done, or the server no longer asks for it: let the admin
  /// into the app with the session they have.
  void enrollmentDone() {
    final current = state;
    if (current is! SignedIn || !current.mustEnroll) return;
    state = SignedIn(current.session);
  }

  /// The server rejected [token]. When it is the signed-in session's, goes
  /// back to sign in and says why; a late answer to an earlier session's
  /// request changes nothing. Called by every request that fails this way;
  /// only the first one does anything.
  void expire(String token) {
    final current = state;
    if (current is! SignedIn || current.session.token != token) return;
    state = const SignedOut(message: sessionExpiredMessage);
    unawaited(ref.read(sessionStoreProvider).clear());
  }

  /// Signs out on purpose. The phone forgets the token at once; telling the
  /// server is best effort, so a server that is down never traps the user.
  Future<void> signOut() async {
    final current = state;
    if (current is! SignedIn) return;
    state = const SignedOut();
    await ref.read(sessionStoreProvider).clear();
    unawaited(_endOnServer(current.session.token));
  }

  Future<void> _endOnServer(String token) async {
    try {
      await ref.read(authRepositoryProvider).logout(token);
    } on Object {
      // Unreachable, or the token is already dead: either way it is gone here.
    }
  }

  void _forget() {
    if (state is SignedIn) state = const SignedOut();
    unawaited(ref.read(sessionStoreProvider).clear());
  }
}
