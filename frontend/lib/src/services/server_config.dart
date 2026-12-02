import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/api/server_url.dart';
import 'package:shared_preferences/shared_preferences.dart';

const serverUrlPrefsKey = 'server_url';

final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError(); // overridden at root
});

/// The saved server base URL, or null before the first connect.
final serverUrlProvider = NotifierProvider<ServerUrlNotifier, Uri?>(
  ServerUrlNotifier.new,
);

class ServerUrlNotifier extends Notifier<Uri?> {
  @override
  Uri? build() {
    final saved = ref
        .watch(sharedPreferencesProvider)
        .getString(serverUrlPrefsKey);
    if (saved == null) return null;
    try {
      return normalizeServerUrl(saved);
    } on InvalidServerUrl {
      return null;
    }
  }

  /// Persists [url] (already normalized and checked) and switches to it.
  Future<void> save(Uri url) async {
    await ref
        .read(sharedPreferencesProvider)
        .setString(serverUrlPrefsKey, url.toString());
    state = url;
  }

  @override
  bool updateShouldNotify(Uri? previous, Uri? next) => previous != next;
}
