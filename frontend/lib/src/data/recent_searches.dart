import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/services/server_config.dart';

/// How many searches the Search page remembers.
const recentSearchLimit = 5;

/// Where the last searches are kept. They belong to one signed-in user on one
/// server, named by the scope, and are never shown to anyone else.
abstract interface class RecentSearchesStore {
  /// The searches saved for [scope], newest first, or none.
  List<String> read(String scope);

  Future<void> write(String scope, List<String> queries);
}

/// Keeps the searches in shared preferences as one JSON string. They are
/// words the person typed, nothing that needs the secure storage.
class PrefsRecentSearchesStore implements RecentSearchesStore {
  PrefsRecentSearchesStore(this._prefs);

  static const _key = 'search.recent';

  final SharedPreferences _prefs;

  @override
  List<String> read(String scope) {
    final raw = _prefs.get(_key);
    if (raw is! String) return const [];
    try {
      final json = jsonDecode(raw);
      if (json is! Map || json['scope'] != scope) return const [];
      final queries = json['queries'];
      if (queries is! List) return const [];
      return List.unmodifiable(queries.whereType<String>());
    } on FormatException {
      return const [];
    }
  }

  @override
  Future<void> write(String scope, List<String> queries) async {
    await _prefs.setString(
      _key,
      jsonEncode({'scope': scope, 'queries': queries}),
    );
  }
}

/// Keeps the searches in memory only: what the app uses until `main` swaps in
/// [PrefsRecentSearchesStore], and what tests use.
class MemoryRecentSearchesStore implements RecentSearchesStore {
  String? _scope;
  List<String> _queries = const [];

  /// How many times the list was written.
  int writes = 0;

  @override
  List<String> read(String scope) => _scope == scope ? _queries : const [];

  @override
  Future<void> write(String scope, List<String> queries) async {
    writes++;
    _scope = scope;
    _queries = List.unmodifiable(queries);
  }
}

/// Where the Search page keeps its recent searches. `main()` overrides this
/// with shared preferences; without an override nothing is kept between
/// launches.
final recentSearchesStoreProvider = Provider<RecentSearchesStore>(
  (ref) => MemoryRecentSearchesStore(),
);

/// `server|username`: whose searches these are. The list is rebuilt when it
/// changes, so another account never sees someone else's words.
final searchScopeProvider = Provider<String>((ref) {
  final server = ref.watch(serverUrlProvider);
  final auth = ref.watch(authProvider);
  final user = auth is SignedIn ? auth.session.username : '';
  return '$server|$user';
});

/// The last [recentSearchLimit] searches, newest first.
final recentSearchesProvider = NotifierProvider<RecentSearches, List<String>>(
  RecentSearches.new,
);

class RecentSearches extends Notifier<List<String>> {
  static final _spaces = RegExp(r'\s+');

  @override
  List<String> build() {
    final scope = ref.watch(searchScopeProvider);
    final saved = ref.watch(recentSearchesStoreProvider).read(scope);
    return List.unmodifiable(saved.take(recentSearchLimit));
  }

  /// Puts [query] first. Spaces at the ends go and runs of spaces inside
  /// become one; a blank query is ignored. An earlier search that only differs
  /// in upper or lower case is replaced, not kept twice.
  Future<void> add(String query) async {
    final words = query.trim().replaceAll(_spaces, ' ');
    if (words.isEmpty) return;
    final key = words.toLowerCase();
    final next = List<String>.unmodifiable(
      [
        words,
        for (final earlier in state)
          if (earlier.toLowerCase() != key) earlier,
      ].take(recentSearchLimit),
    );
    await _set(next);
  }

  /// Forgets every search.
  Future<void> clear() async {
    if (state.isEmpty) return;
    await _set(const []);
  }

  Future<void> _set(List<String> next) async {
    // The scope is read now: if the account changes while the write is
    // waiting, the list still goes to the account it belongs to.
    final scope = ref.read(searchScopeProvider);
    final store = ref.read(recentSearchesStoreProvider);
    state = next;
    try {
      await store.write(scope, next);
    } on Object {
      // The list on screen is right for this launch; only the next launch
      // misses it. Not worth an error on a page that is only a convenience.
    }
  }
}
