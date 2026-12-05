import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/auth/session.dart';
import 'package:tempo/src/auth/session_store.dart';

const _alice = Session(token: 'tok-alice', username: 'alice', role: 'admin');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Session', () {
    test('survives a round trip through JSON', () {
      final back = Session.fromJson(_alice.toJson());
      expect(back.token, 'tok-alice');
      expect(back.username, 'alice');
      expect(back.role, 'admin');
    });

    test('knows an admin from a member', () {
      expect(_alice.isAdmin, isTrue);
      expect(
        const Session(token: 't', username: 'bob', role: 'user').isAdmin,
        isFalse,
      );
    });

    test('is not made from JSON without a token or a username', () {
      expect(Session.tryParse({'username': 'a', 'role': 'user'}), isNull);
      expect(Session.tryParse({'token': 't', 'role': 'user'}), isNull);
      expect(Session.tryParse({'token': '', 'username': 'a'}), isNull);
      expect(Session.tryParse('nope'), isNull);
    });
  });

  group('SecureSessionStore', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
    });

    test('reads nothing before anyone signed in', () async {
      expect(await SecureSessionStore().read(), isNull);
    });

    test('a session written by one store is read by a new one', () async {
      // Kill and reopen: the second store is what a new process builds.
      await SecureSessionStore().write(_alice);
      final reopened = await SecureSessionStore().read();
      expect(reopened?.token, 'tok-alice');
      expect(reopened?.username, 'alice');
      expect(reopened?.role, 'admin');
    });

    test('clear signs the next launch out', () async {
      final store = SecureSessionStore();
      await store.write(_alice);
      await store.clear();
      expect(await SecureSessionStore().read(), isNull);
    });

    test('a newer session replaces the older one', () async {
      final store = SecureSessionStore();
      await store.write(_alice);
      await store.write(
        const Session(token: 'tok-bob', username: 'bob', role: 'user'),
      );
      expect((await store.read())?.username, 'bob');
    });

    test('a stored value that is not a session reads as signed out', () async {
      FlutterSecureStorage.setMockInitialValues({'session': 'not json'});
      final store = SecureSessionStore();
      expect(await store.read(), isNull);
      // The unreadable value is dropped rather than failing on every launch.
      expect(await const FlutterSecureStorage().read(key: 'session'), isNull);
    });

    test('a storage failure reads as signed out instead of crashing', () async {
      expect(await SecureSessionStore(_BrokenStorage()).read(), isNull);
    });

    test('the token never goes to plain shared preferences', () async {
      await SecureSessionStore().write(_alice);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), isEmpty);
    });
  });

  group('MemorySessionStore', () {
    test('keeps, replaces and clears a session', () async {
      final store = MemorySessionStore();
      expect(await store.read(), isNull);
      await store.write(_alice);
      expect((await store.read())?.username, 'alice');
      await store.clear();
      expect(await store.read(), isNull);
    });

    test('can start with a session', () async {
      expect((await MemorySessionStore(_alice).read())?.token, 'tok-alice');
    });
  });
}

class _BrokenStorage extends FlutterSecureStorage {
  const _BrokenStorage();

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => throw StateError('keystore unavailable');
}
