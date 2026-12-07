import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/auth/session.dart';
import 'package:tempo/src/auth/session_store.dart';
import 'package:tempo/src/data/providers.dart';
import 'package:tempo/src/services/server_config.dart';

const _alice = Session(token: 'tok-alice', username: 'alice', role: 'admin');
const _bob = Session(token: 'tok-bob', username: 'bob', role: 'user');
const _server = 'http://tempo.test:8081';

void main() {
  late List<http.Request> sent;
  late MemorySessionStore store;
  late bool serverDown;

  Future<ProviderContainer> container({
    Session? initial,
    String? server = _server,
  }) async {
    SharedPreferences.setMockInitialValues({serverUrlPrefsKey: ?server});
    final prefs = await SharedPreferences.getInstance();
    store = MemorySessionStore(initial);
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        sessionStoreProvider.overrideWithValue(store),
        initialSessionProvider.overrideWithValue(initial),
        httpClientProvider.overrideWithValue(
          MockClient((request) async {
            sent.add(request);
            if (serverDown) throw http.ClientException('refused');
            return http.Response('', 204);
          }),
        ),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  setUp(() {
    sent = [];
    serverDown = false;
  });

  group('the state at launch', () {
    test('is signed in when a session was stored', () async {
      final c = await container(initial: _alice);
      final state = c.read(authProvider);
      expect(state, isA<SignedIn>());
      expect(c.read(authProvider.notifier).token, 'tok-alice');
      expect((state as SignedIn).session.username, 'alice');
    });

    test('is signed out, with no message, when nothing was stored', () async {
      final c = await container();
      final state = c.read(authProvider);
      expect(state, isA<SignedOut>());
      expect((state as SignedOut).message, isNull);
      expect(c.read(authProvider.notifier).token, isNull);
    });
  });

  group('signing in', () {
    test('keeps the session for the next launch', () async {
      final c = await container();
      await c.read(authProvider.notifier).signIn(_bob);
      expect(c.read(authProvider), isA<SignedIn>());
      expect(c.read(authProvider.notifier).token, 'tok-bob');
      expect((await store.read())?.token, 'tok-bob');
    });
  });

  group('an expired session', () {
    test('signs out with the expiry message and forgets the token', () async {
      final c = await container(initial: _alice);
      c.read(authProvider.notifier).expire('tok-alice');
      final state = c.read(authProvider);
      expect(state, isA<SignedOut>());
      expect(
        (state as SignedOut).message,
        'Your session expired, please sign in again',
      );
      expect(c.read(authProvider.notifier).token, isNull);
      await Future<void>.delayed(Duration.zero);
      expect(await store.read(), isNull);
    });

    test('says nothing when nobody was signed in', () async {
      final c = await container();
      c.read(authProvider.notifier).expire('tok-alice');
      expect((c.read(authProvider) as SignedOut).message, isNull);
    });

    test('several failing requests sign out once', () async {
      final c = await container(initial: _alice);
      var changes = 0;
      c.listen(authProvider, (_, _) => changes++);
      final auth = c.read(authProvider.notifier);
      auth
        ..expire('tok-alice')
        ..expire('tok-alice')
        ..expire('tok-alice');
      expect(changes, 1);
    });

    test(
      'a late answer to the old session leaves the new one signed in',
      () async {
        final c = await container(initial: _alice);
        final auth = c.read(authProvider.notifier);
        auth.expire('tok-alice');
        await auth.signIn(_bob);
        auth.expire('tok-alice');
        expect(c.read(authProvider), isA<SignedIn>());
        expect(auth.token, 'tok-bob');
        expect((await store.read())?.token, 'tok-bob');
      },
    );

    test('a late enrollment demand for the old session holds nobody', () async {
      final c = await container(initial: _bob);
      final auth = c.read(authProvider.notifier);
      await auth.signOut();
      await auth.signIn(_alice);
      auth.requireEnrollment('tok-bob');
      expect((c.read(authProvider) as SignedIn).mustEnroll, isFalse);
      auth.requireEnrollment('tok-alice');
      expect((c.read(authProvider) as SignedIn).mustEnroll, isTrue);
    });

    test('a new sign in clears the message', () async {
      final c = await container(initial: _alice);
      final auth = c.read(authProvider.notifier);
      auth.expire('tok-alice');
      await auth.signIn(_bob);
      expect(c.read(authProvider), isA<SignedIn>());
    });
  });

  group('signing out', () {
    test('forgets the token and tells the server, with that token', () async {
      final c = await container(initial: _alice);
      await c.read(authProvider.notifier).signOut();
      final state = c.read(authProvider);
      expect(state, isA<SignedOut>());
      expect((state as SignedOut).message, isNull);
      expect(await store.read(), isNull);
      await Future<void>.delayed(Duration.zero);
      final request = sent.single;
      expect(request.url.path, '/api/v1/logout');
      expect(request.headers['authorization'], 'Bearer tok-alice');
    });

    test('still signs out when the server cannot be reached', () async {
      serverDown = true;
      final c = await container(initial: _alice);
      await c.read(authProvider.notifier).signOut();
      expect(c.read(authProvider), isA<SignedOut>());
      expect(await store.read(), isNull);
    });

    test('does nothing when nobody is signed in', () async {
      final c = await container();
      await c.read(authProvider.notifier).signOut();
      expect(sent, isEmpty);
    });
  });

  group('the server', () {
    test('another server ends the session', () async {
      final c = await container(initial: _alice);
      c.read(authProvider);
      await c
          .read(serverUrlProvider.notifier)
          .save(Uri.parse('http://other.test:8081'));
      expect(c.read(authProvider), isA<SignedOut>());
      expect((c.read(authProvider) as SignedOut).message, isNull);
      await Future<void>.delayed(Duration.zero);
      expect(await store.read(), isNull);
    });

    test('saving the same server keeps the session', () async {
      final c = await container(initial: _alice);
      c.read(authProvider);
      await c.read(serverUrlProvider.notifier).save(Uri.parse(_server));
      expect(c.read(authProvider), isA<SignedIn>());
    });

    test('the first server a fresh install connects to keeps it', () async {
      final c = await container(initial: _alice, server: null);
      c.read(authProvider);
      await c.read(serverUrlProvider.notifier).save(Uri.parse(_server));
      expect(c.read(authProvider), isA<SignedIn>());
    });
  });

  group('headers for media', () {
    test('carry the bearer token while signed in', () async {
      final c = await container(initial: _alice);
      expect(c.read(authHeadersProvider), {
        'Authorization': 'Bearer tok-alice',
      });
    });

    test('are empty while signed out and follow a sign out', () async {
      final c = await container(initial: _alice);
      expect(c.read(authHeadersProvider), isNotEmpty);
      c.read(authProvider.notifier).expire('tok-alice');
      expect(c.read(authHeadersProvider), isEmpty);
    });
  });
}
