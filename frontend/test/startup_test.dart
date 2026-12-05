import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/auth/session.dart';
import 'package:tempo/src/startup.dart';

import 'support/fakes.dart';

const _alice = Session(token: 'tok-alice', username: 'alice', role: 'admin');

/// Three loaders that finish when the test says so, and a record of the order
/// they were started in.
///
/// Make one inside the zone that watches for unhandled errors: a future only
/// hands its error to listeners in the same error zone.
class _Loaders {
  final prefsDone = Completer<SharedPreferences>();
  final sessionDone = Completer<Session?>();
  final audioDone = Completer<TempoAudioHandler>();
  final started = <String>[];

  Future<Startup> load() => loadStartup(
    prefs: () {
      started.add('prefs');
      return prefsDone.future;
    },
    session: () {
      started.add('session');
      return sessionDone.future;
    },
    audio: () {
      started.add('audio');
      return audioDone.future;
    },
  );
}

/// What [load] fails with, or null when it succeeds.
Future<Object?> _failureOf(Future<Startup> load) =>
    load.then<Object?>((_) => null, onError: (Object error) => error);

/// Runs [body] and returns the errors that nobody handled while it ran.
Future<List<Object>> _unhandledDuring(
  Future<void> Function(_Loaders loaders) body,
) async {
  final unhandled = <Object>[];
  await runZonedGuarded(
    () => body(_Loaders()),
    (error, stack) => unhandled.add(error),
  );
  return unhandled;
}

Matcher _stateError(String message) =>
    isA<StateError>().having((e) => e.message, 'message', message);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('loadStartup', () {
    test('starts every loader before any of them has finished', () async {
      final loaders = _Loaders();
      final result = loaders.load();

      // Nothing has completed yet, so all three being started now means they
      // are waiting side by side and not one after the other.
      expect(loaders.started, unorderedEquals(['prefs', 'session', 'audio']));

      loaders.prefsDone.complete(await SharedPreferences.getInstance());
      loaders.sessionDone.complete(_alice);
      loaders.audioDone.complete(FakeAudioHandler());
      await result;
    });

    test('starts the loaders in the order they were given', () async {
      final loaders = _Loaders();
      final result = loaders.load();
      expect(loaders.started, ['prefs', 'session', 'audio']);

      loaders.prefsDone.complete(await SharedPreferences.getInstance());
      loaders.sessionDone.complete(null);
      loaders.audioDone.complete(FakeAudioHandler());
      await result;
    });

    test('waits for the slowest loader', () async {
      final loaders = _Loaders();
      var done = false;
      final result = loaders.load().whenComplete(() => done = true);

      loaders.prefsDone.complete(await SharedPreferences.getInstance());
      loaders.sessionDone.complete(_alice);
      await pumpEventQueue();
      expect(done, isFalse, reason: 'the audio handler is still starting');

      loaders.audioDone.complete(FakeAudioHandler());
      await result;
      expect(done, isTrue);
    });

    test('carries what each loader returned', () async {
      final prefs = await SharedPreferences.getInstance();
      final handler = FakeAudioHandler();
      final loaders = _Loaders();
      final result = loaders.load();

      // Finished in a different order than they were started.
      loaders.audioDone.complete(handler);
      loaders.sessionDone.complete(_alice);
      loaders.prefsDone.complete(prefs);

      final startup = await result;
      expect(startup.prefs, same(prefs));
      expect(startup.session, same(_alice));
      expect(startup.audioHandler, same(handler));
    });

    test('carries a missing session as null', () async {
      final loaders = _Loaders();
      final result = loaders.load();
      loaders.prefsDone.complete(await SharedPreferences.getInstance());
      loaders.sessionDone.complete(null);
      loaders.audioDone.complete(FakeAudioHandler());

      expect((await result).session, isNull);
    });

    test('fails with the error of a loader that fails, and the others '
        'finishing later raise nothing unhandled', () async {
      final unhandled = await _unhandledDuring((loaders) async {
        final failure = _failureOf(loaders.load());

        loaders.sessionDone.completeError(StateError('keystore'));
        expect(await failure, _stateError('keystore'));

        // The slower loaders end afterwards, one badly and one well. Neither
        // may escape as an unhandled error.
        loaders.prefsDone.completeError(StateError('prefs, too late'));
        loaders.audioDone.complete(FakeAudioHandler());
        await pumpEventQueue();
      });

      expect(unhandled, isEmpty);
    });

    test('fails with the first error when several loaders fail', () async {
      final unhandled = await _unhandledDuring((loaders) async {
        final failure = _failureOf(loaders.load());

        loaders.audioDone.completeError(StateError('audio first'));
        loaders.prefsDone.completeError(StateError('prefs second'));
        loaders.sessionDone.completeError(StateError('session third'));

        expect(await failure, _stateError('audio first'));
        await pumpEventQueue();
      });

      expect(unhandled, isEmpty);
    });

    test('fails without waiting for the slower loaders', () async {
      final unhandled = await _unhandledDuring((loaders) async {
        final failure = _failureOf(loaders.load());

        // Prefs and the audio handler never finish in this test.
        loaders.sessionDone.completeError(StateError('keystore'));

        expect(await failure, _stateError('keystore'));
      });

      expect(unhandled, isEmpty);
    });

    test('a loader that throws before returning a future fails the same way, '
        'and the loaders already started raise nothing unhandled', () async {
      final unhandled = await _unhandledDuring((loaders) async {
        final failure = _failureOf(
          loadStartup(
            prefs: () => loaders.prefsDone.future,
            session: () => loaders.sessionDone.future,
            audio: () => throw StateError('no channel'),
          ),
        );

        expect(await failure, _stateError('no channel'));

        loaders.prefsDone.completeError(StateError('prefs, too late'));
        loaders.sessionDone.completeError(StateError('session, too late'));
        await pumpEventQueue();
      });

      expect(unhandled, isEmpty);
    });
  });
}
