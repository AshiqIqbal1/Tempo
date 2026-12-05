import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/auth/session.dart';

/// What the app needs in hand before its first frame.
class Startup {
  const Startup({
    required this.prefs,
    required this.session,
    required this.audioHandler,
  });

  final SharedPreferences prefs;

  /// The session saved by the last launch, or null when nobody was signed in.
  final Session? session;

  final TempoAudioHandler audioHandler;
}

/// Runs the three independent waits of startup side by side, so the wait is
/// the slowest of them and not their sum.
///
/// Each loader is started before any is awaited. If one fails, the returned
/// future fails with the first error. The loaders still running are not left
/// with an unhandled error: [Future.wait] listens to all of them.
Future<Startup> loadStartup({
  required Future<SharedPreferences> Function() prefs,
  required Future<Session?> Function() session,
  required Future<TempoAudioHandler> Function() audio,
}) async {
  final loadedPrefs = _start(prefs);
  final loadedSession = _start(session);
  final loadedAudio = _start(audio);

  // Future.wait keeps the original error (a record's `.wait` would wrap it),
  // but it loses the types, so the values are read back from the futures,
  // which are all complete by then. With eagerError the first failure ends
  // the wait at once instead of after the slowest loader; the errors of the
  // others that come later are still listened to, and dropped.
  await Future.wait<void>([
    loadedPrefs,
    loadedSession,
    loadedAudio,
  ], eagerError: true);

  return Startup(
    prefs: await loadedPrefs,
    session: await loadedSession,
    audioHandler: await loadedAudio,
  );
}

/// Starts [load] right away. A loader that throws before it returns a future
/// fails the future this returns, as one that fails later would.
Future<T> _start<T>(Future<T> Function() load) async => load();
