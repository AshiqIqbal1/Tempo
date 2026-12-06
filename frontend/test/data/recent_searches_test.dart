import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/auth/session.dart';
import 'package:tempo/src/data/recent_searches.dart';
import 'package:tempo/src/services/server_config.dart';

const _key = 'search.recent';

/// A scope the test can move after the container is built. Starts as a scope
/// nobody has stored anything for.
final _scope = NotifierProvider<_ScopeSource, String>(_ScopeSource.new);

class _ScopeSource extends Notifier<String> {
  @override
  String build() => 'srv|nobody';
}

Future<PrefsRecentSearchesStore> _prefsStore([
  Map<String, Object> initial = const {},
]) async {
  SharedPreferences.setMockInitialValues(initial);
  return PrefsRecentSearchesStore(await SharedPreferences.getInstance());
}

ProviderContainer _container(
  RecentSearchesStore store, {
  String scope = 'srv|ana',
}) {
  final c = ProviderContainer(
    overrides: [
      recentSearchesStoreProvider.overrideWithValue(store),
      searchScopeProvider.overrideWithValue(scope),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

void main() {
  test('the list is limited to five', () {
    expect(recentSearchLimit, 5);
  });

  group('PrefsRecentSearchesStore', () {
    test('reads nothing when nothing was written', () async {
      final store = await _prefsStore();
      expect(store.read('srv|ana'), isEmpty);
    });

    test('what was written comes back, in order', () async {
      final store = await _prefsStore();
      await store.write('srv|ana', ['lofi', 'jazz', 'Miles Davis']);
      expect(store.read('srv|ana'), ['lofi', 'jazz', 'Miles Davis']);
    });

    test('it is kept as JSON under search.recent with its scope', () async {
      final store = await _prefsStore();
      await store.write('srv|ana', ['lofi', 'jazz']);
      final prefs = await SharedPreferences.getInstance();
      expect(jsonDecode(prefs.getString(_key)!), {
        'scope': 'srv|ana',
        'queries': ['lofi', 'jazz'],
      });
    });

    test('a new store over the same preferences sees the list', () async {
      final store = await _prefsStore();
      await store.write('srv|ana', ['lofi']);
      final again = PrefsRecentSearchesStore(
        await SharedPreferences.getInstance(),
      );
      expect(again.read('srv|ana'), ['lofi']);
    });

    test('another scope sees nothing', () async {
      final store = await _prefsStore();
      await store.write('srv|ana', ['lofi']);
      expect(store.read('srv|ben'), isEmpty);
      expect(store.read('other|ana'), isEmpty);
      expect(store.read('srv|ana'), ['lofi']);
    });

    test('writing for another scope replaces the list', () async {
      final store = await _prefsStore();
      await store.write('srv|ana', ['lofi']);
      await store.write('srv|ben', ['rock']);
      expect(store.read('srv|ana'), isEmpty);
      expect(store.read('srv|ben'), ['rock']);
    });

    test('bad JSON reads as nothing', () async {
      final store = await _prefsStore({_key: '{not json'});
      expect(store.read('srv|ana'), isEmpty);
    });

    test('JSON of the wrong shape reads as nothing', () async {
      for (final raw in [
        '[]',
        '"lofi"',
        '12',
        'null',
        '{}',
        jsonEncode({'scope': 'srv|ana'}),
        jsonEncode({'scope': 'srv|ana', 'queries': 'lofi'}),
        jsonEncode({
          'scope': 'srv|ana',
          'queries': {'a': 'b'},
        }),
      ]) {
        final store = await _prefsStore({_key: raw});
        expect(store.read('srv|ana'), isEmpty, reason: raw);
      }
    });

    test(
      'a value that is not a string under the key reads as nothing',
      () async {
        final store = await _prefsStore({_key: 7});
        expect(store.read('srv|ana'), isEmpty);
      },
    );

    test('entries that are not strings are skipped', () async {
      final store = await _prefsStore({
        _key: jsonEncode({
          'scope': 'srv|ana',
          'queries': [
            'lofi',
            3,
            null,
            ['x'],
            {'a': 1},
            'jazz',
            true,
          ],
        }),
      });
      expect(store.read('srv|ana'), ['lofi', 'jazz']);
    });
  });

  group('MemoryRecentSearchesStore', () {
    test('reads back what was written, for that scope only', () async {
      final store = MemoryRecentSearchesStore();
      expect(store.read('srv|ana'), isEmpty);
      await store.write('srv|ana', ['lofi', 'jazz']);
      expect(store.read('srv|ana'), ['lofi', 'jazz']);
      expect(store.read('srv|ben'), isEmpty);
    });

    test('writing for another scope replaces the list', () async {
      final store = MemoryRecentSearchesStore();
      await store.write('srv|ana', ['lofi']);
      await store.write('srv|ben', ['rock']);
      expect(store.read('srv|ana'), isEmpty);
      expect(store.read('srv|ben'), ['rock']);
    });

    test('the list it hands out is not the caller\'s list', () async {
      final store = MemoryRecentSearchesStore();
      final mine = ['lofi'];
      await store.write('srv|ana', mine);
      mine.add('changed');
      expect(store.read('srv|ana'), ['lofi']);
    });
  });

  group('searchScopeProvider', () {
    ProviderContainer scopeContainer({Uri? server, Session? session}) {
      final c = ProviderContainer(
        overrides: [
          serverUrlProvider.overrideWith(() => _FixedServer(server)),
          initialSessionProvider.overrideWithValue(session),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('is the server and the signed in user', () {
      final c = scopeContainer(
        server: Uri.parse('http://tempo.test:8081'),
        session: const Session(token: 't', username: 'ana', role: 'user'),
      );
      expect(c.read(searchScopeProvider), 'http://tempo.test:8081|ana');
    });

    test('has no user while signed out', () {
      final c = scopeContainer(server: Uri.parse('http://tempo.test:8081'));
      expect(c.read(searchScopeProvider), 'http://tempo.test:8081|');
    });

    test('differs between two users on the same server', () {
      final server = Uri.parse('http://tempo.test:8081');
      final ana = scopeContainer(
        server: server,
        session: const Session(token: 't', username: 'ana', role: 'user'),
      );
      final ben = scopeContainer(
        server: server,
        session: const Session(token: 't', username: 'ben', role: 'user'),
      );
      expect(
        ana.read(searchScopeProvider),
        isNot(ben.read(searchScopeProvider)),
      );
    });
  });

  group('recentSearchesProvider', () {
    test('starts with what the store holds for this scope', () async {
      final store = MemoryRecentSearchesStore();
      await store.write('srv|ana', ['lofi', 'jazz']);
      final c = _container(store);
      expect(c.read(recentSearchesProvider), ['lofi', 'jazz']);
    });

    test('with the default store it starts empty', () {
      final c = ProviderContainer(
        overrides: [searchScopeProvider.overrideWithValue('srv|ana')],
      );
      addTearDown(c.dispose);
      expect(c.read(recentSearchesProvider), isEmpty);
    });

    test('shows at most five of a longer stored list', () async {
      final store = MemoryRecentSearchesStore();
      await store.write('srv|ana', ['a', 'b', 'c', 'd', 'e', 'f', 'g']);
      final c = _container(store);
      expect(c.read(recentSearchesProvider), ['a', 'b', 'c', 'd', 'e']);
    });

    test('the newest search comes first', () async {
      final c = _container(MemoryRecentSearchesStore());
      final notifier = c.read(recentSearchesProvider.notifier);
      await notifier.add('lofi');
      await notifier.add('jazz');
      await notifier.add('rock');
      expect(c.read(recentSearchesProvider), ['rock', 'jazz', 'lofi']);
    });

    test('a repeat moves to the front without a second copy', () async {
      final c = _container(MemoryRecentSearchesStore());
      final notifier = c.read(recentSearchesProvider.notifier);
      await notifier.add('lofi');
      await notifier.add('jazz');
      await notifier.add('lofi');
      expect(c.read(recentSearchesProvider), ['lofi', 'jazz']);
    });

    test(
      'a repeat that differs only in case replaces the earlier one',
      () async {
        final c = _container(MemoryRecentSearchesStore());
        final notifier = c.read(recentSearchesProvider.notifier);
        await notifier.add('Miles Davis');
        await notifier.add('jazz');
        await notifier.add('miles davis');
        expect(c.read(recentSearchesProvider), ['miles davis', 'jazz']);
        await notifier.add('JAZZ');
        expect(c.read(recentSearchesProvider), ['JAZZ', 'miles davis']);
      },
    );

    test('keeps the five newest and drops the oldest', () async {
      final c = _container(MemoryRecentSearchesStore());
      final notifier = c.read(recentSearchesProvider.notifier);
      for (final q in ['a', 'b', 'c', 'd', 'e', 'f', 'g']) {
        await notifier.add(q);
      }
      expect(c.read(recentSearchesProvider), ['g', 'f', 'e', 'd', 'c']);
    });

    test('a repeat at the limit does not push anything out', () async {
      final c = _container(MemoryRecentSearchesStore());
      final notifier = c.read(recentSearchesProvider.notifier);
      for (final q in ['a', 'b', 'c', 'd', 'e']) {
        await notifier.add(q);
      }
      await notifier.add('A');
      expect(c.read(recentSearchesProvider), ['A', 'e', 'd', 'c', 'b']);
    });

    test('trims the words and collapses runs of spaces', () async {
      final c = _container(MemoryRecentSearchesStore());
      final notifier = c.read(recentSearchesProvider.notifier);
      await notifier.add('  miles   davis \t kind\nof blue  ');
      expect(c.read(recentSearchesProvider), ['miles davis kind of blue']);
      await notifier.add('Miles Davis  Kind of Blue');
      expect(c.read(recentSearchesProvider), ['Miles Davis Kind of Blue']);
    });

    test('a blank search is ignored', () async {
      final store = MemoryRecentSearchesStore();
      final c = _container(store);
      final notifier = c.read(recentSearchesProvider.notifier);
      await notifier.add('lofi');
      final writes = store.writes;
      await notifier.add('');
      await notifier.add('   ');
      await notifier.add('\t\n');
      expect(c.read(recentSearchesProvider), ['lofi']);
      expect(store.writes, writes);
    });

    test('every add is written to the store under the scope', () async {
      final store = MemoryRecentSearchesStore();
      final c = _container(store);
      final notifier = c.read(recentSearchesProvider.notifier);
      await notifier.add('lofi');
      await notifier.add('jazz');
      expect(store.read('srv|ana'), ['jazz', 'lofi']);
      expect(store.read('srv|ben'), isEmpty);
    });

    test('the list is there when the account opens the app again', () async {
      final store = await _prefsStore();
      final first = _container(store);
      await first.read(recentSearchesProvider.notifier).add('lofi');
      await first.read(recentSearchesProvider.notifier).add('jazz');

      final second = _container(
        PrefsRecentSearchesStore(await SharedPreferences.getInstance()),
      );
      expect(second.read(recentSearchesProvider), ['jazz', 'lofi']);
    });

    test('the state changes before the write finishes', () async {
      final store = _GatedStore();
      final c = _container(store);
      final done = c.read(recentSearchesProvider.notifier).add('lofi');
      expect(c.read(recentSearchesProvider), ['lofi']);
      expect(store.read('srv|ana'), isEmpty);
      store.release();
      await done;
      expect(store.read('srv|ana'), ['lofi']);
    });

    test('the clear empties the list and the store', () async {
      final store = MemoryRecentSearchesStore();
      final c = _container(store);
      final notifier = c.read(recentSearchesProvider.notifier);
      await notifier.add('lofi');
      await notifier.add('jazz');
      await notifier.clear();
      expect(c.read(recentSearchesProvider), isEmpty);
      expect(store.read('srv|ana'), isEmpty);
    });

    test('the state changes before the clear finishes', () async {
      final store = _GatedStore('srv|ana', ['lofi', 'jazz']);
      final c = _container(store);
      expect(c.read(recentSearchesProvider), ['lofi', 'jazz']);
      final done = c.read(recentSearchesProvider.notifier).clear();
      expect(c.read(recentSearchesProvider), isEmpty);
      expect(store.read('srv|ana'), ['lofi', 'jazz']);
      store.release();
      await done;
      expect(store.read('srv|ana'), isEmpty);
    });

    test('clearing an empty list is harmless', () async {
      final c = _container(MemoryRecentSearchesStore());
      await c.read(recentSearchesProvider.notifier).clear();
      expect(c.read(recentSearchesProvider), isEmpty);
    });

    test('a list can be started again after a clear', () async {
      final c = _container(MemoryRecentSearchesStore());
      final notifier = c.read(recentSearchesProvider.notifier);
      await notifier.add('lofi');
      await notifier.clear();
      await notifier.add('jazz');
      expect(c.read(recentSearchesProvider), ['jazz']);
    });

    test('another scope sees nothing of this one', () async {
      final store = MemoryRecentSearchesStore();
      final ana = _container(store);
      await ana.read(recentSearchesProvider.notifier).add('lofi');

      final ben = _container(store, scope: 'srv|ben');
      expect(ben.read(recentSearchesProvider), isEmpty);
      expect(ana.read(recentSearchesProvider), ['lofi']);
    });

    test('changing the scope swaps the list the notifier shows', () async {
      final store = _ManyScopesStore({
        'srv|ana': ['lofi'],
        'srv|ben': ['rock', 'pop'],
      });
      final c = ProviderContainer(
        overrides: [
          recentSearchesStoreProvider.overrideWithValue(store),
          searchScopeProvider.overrideWith((ref) => ref.watch(_scope)),
        ],
      );
      addTearDown(c.dispose);
      expect(c.read(recentSearchesProvider), isEmpty);
      c.read(_scope.notifier).state = 'srv|ana';
      expect(c.read(recentSearchesProvider), ['lofi']);
      c.read(_scope.notifier).state = 'srv|ben';
      expect(c.read(recentSearchesProvider), ['rock', 'pop']);
      c.read(_scope.notifier).state = 'srv|ana';
      expect(c.read(recentSearchesProvider), ['lofi']);
    });

    test('a search goes to the account that is signed in now', () async {
      final store = _ManyScopesStore({});
      final c = ProviderContainer(
        overrides: [
          recentSearchesStoreProvider.overrideWithValue(store),
          searchScopeProvider.overrideWith((ref) => ref.watch(_scope)),
        ],
      );
      addTearDown(c.dispose);
      c.read(_scope.notifier).state = 'srv|ana';
      await c.read(recentSearchesProvider.notifier).add('lofi');
      c.read(_scope.notifier).state = 'srv|ben';
      expect(c.read(recentSearchesProvider), isEmpty);
      await c.read(recentSearchesProvider.notifier).add('rock');
      expect(store.read('srv|ana'), ['lofi']);
      expect(store.read('srv|ben'), ['rock']);
    });

    test('a store that fails to write does not lose the shown list', () async {
      final c = _container(_FailingStore());
      final notifier = c.read(recentSearchesProvider.notifier);
      await notifier.add('lofi');
      expect(c.read(recentSearchesProvider), ['lofi']);
    });
  });
}

class _FixedServer extends ServerUrlNotifier {
  _FixedServer(this._uri);
  final Uri? _uri;

  @override
  Uri? build() => _uri;
}

/// A store whose write waits until [release] is called.
class _GatedStore implements RecentSearchesStore {
  _GatedStore([this._scope, this._queries = const []]);

  final _gate = Completer<void>();
  String? _scope;
  List<String> _queries;

  void release() => _gate.complete();

  @override
  List<String> read(String scope) => _scope == scope ? _queries : const [];

  @override
  Future<void> write(String scope, List<String> queries) async {
    await _gate.future;
    _scope = scope;
    _queries = List.of(queries);
  }
}

/// A store that holds a list for every scope at once.
class _ManyScopesStore implements RecentSearchesStore {
  _ManyScopesStore(this._lists);
  final Map<String, List<String>> _lists;

  @override
  List<String> read(String scope) => _lists[scope] ?? const [];

  @override
  Future<void> write(String scope, List<String> queries) async {
    _lists[scope] = List.of(queries);
  }
}

class _FailingStore implements RecentSearchesStore {
  @override
  List<String> read(String scope) => const [];

  @override
  Future<void> write(String scope, List<String> queries) async {
    throw StateError('disk full');
  }
}
