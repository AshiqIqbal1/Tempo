import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tempo/src/assistant/ask_request.dart';
import 'package:tempo/src/assistant/handoff.dart';
import 'package:tempo/src/assistant/providers.dart';
import 'package:tempo/src/assistant/storage.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/audio/queue_providers.dart';
import 'package:tempo/src/audio/queue_keeper.dart';
import 'package:tempo/src/audio/queue_store.dart';
import 'package:tempo/src/audio/stream_quality.dart';
import 'package:tempo/src/audio/stream_quality_providers.dart';
import 'package:tempo/src/auth/auth.dart';
import 'package:tempo/src/auth/session_store.dart';
import 'package:tempo/src/data/recent_searches.dart';
import 'package:tempo/src/links/connect_link.dart';
import 'package:tempo/src/services/server_config.dart';
import 'package:tempo/src/services/service.dart';
import 'package:tempo/src/startup.dart';
import 'package:tempo/src/theme/appearance.dart';
import 'package:tempo/src/theme/appearance_providers.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/views/assistant/assistant_page.dart';
import 'package:tempo/src/views/connect_server.dart';
import 'package:tempo/src/views/library.dart';
import 'package:tempo/src/views/login.dart';
import 'package:tempo/src/views/playlists.dart';
import 'package:tempo/src/views/search.dart';
import 'package:tempo/src/views/settings.dart';
import 'package:tempo/src/views/two_step.dart';
import 'package:tempo/src/widgets/accent_scope.dart';
import 'package:tempo/src/widgets/cover.dart';
import 'package:tempo/src/widgets/mini_player.dart';
import 'package:tempo/src/widgets/nav_bar.dart';
import 'package:tempo/src/widgets/tab_navigator.dart';
import 'package:shared_preferences/shared_preferences.dart';

late TempoAudioHandler _audioHandler;

const tempoAudioServiceConfig = AudioServiceConfig(
  androidNotificationChannelId: 'io.github.ashiqiqbal1.tempo.channel.audio',
  androidNotificationChannelName: 'Tempo',
  androidNotificationOngoing: true,
  androidNotificationIcon: 'drawable/ic_stat_tempo',
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // The link source is made before anything is awaited so a link that starts
  // the app is not lost.
  final links = AppLinksSource();

  // The saved preferences, the session saved by the last launch (so the app
  // opens signed in) and the audio service do not depend on each other, so
  // they start together and the first frame waits for the slowest.
  const sessionStore = SecureSessionStore();
  final startup = await loadStartup(
    prefs: SharedPreferences.getInstance,
    session: sessionStore.read,
    audio: () => AudioService.init(
      builder: () => TempoAudioHandler(),
      config: tempoAudioServiceConfig,
    ),
  );
  final prefs = startup.prefs;
  _audioHandler = startup.audioHandler;

  runApp(
    ProviderScope(
      overrides: [
        audioHandlerProvider.overrideWithValue(_audioHandler),
        sharedPreferencesProvider.overrideWithValue(prefs),
        sessionStoreProvider.overrideWithValue(sessionStore),
        queueStoreProvider.overrideWithValue(PrefsQueueStore(prefs)),
        recentSearchesStoreProvider.overrideWithValue(
          PrefsRecentSearchesStore(prefs),
        ),
        initialSessionProvider.overrideWithValue(startup.session),
        deepLinkSourceProvider.overrideWithValue(links),
        appearanceStorageProvider.overrideWithValue(
          PrefsAppearanceStorage(prefs),
        ),
        streamingStorageProvider.overrideWithValue(
          PrefsStreamingStorage(prefs),
        ),
        assistantStorageProvider.overrideWithValue(
          PrefsAssistantStorage(prefs),
        ),
      ],
      child: const TempoApp(),
    ),
  );
}

class TempoApp extends ConsumerWidget {
  const TempoApp({super.key, this.home});

  /// What to show first. The server gate unless a test or preview says
  /// otherwise.
  final Widget? home;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    final headers = ref.watch(authHeadersProvider);
    return MaterialApp(
      navigatorKey: ref.watch(rootNavigatorKeyProvider),
      debugShowCheckedModeBanner: false,
      theme: buildTempoTheme(
        pureBlack: appearance.pureBlack,
        motion: appearance.motion,
      ),
      themeAnimationDuration: appearance.motion
          ? kThemeAnimationDuration
          : Duration.zero,
      // Every route, sheet and dialog sits under the accent of what is
      // playing, and the system bars follow the background. Covers on every
      // screen are fetched with the session, and a connect link opens its
      // screen over whatever is showing.
      builder: (context, child) => ConnectLinkListener(
        child: CoverHeaders(
          headers: headers,
          child: _StreamQualitySync(
            child: _SystemBars(
              child: NowPlayingAccentScope(
                child: child ?? const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      ),
      home: home ?? const ServerGate(),
    );
  }
}

/// Tells the audio handler the stream quality in force, now and whenever it
/// changes (a new choice, or the phone moves between Wi-Fi and mobile data).
/// A queue takes the quality when it is built; a change does not reach a
/// queue already playing.
class _StreamQualitySync extends ConsumerStatefulWidget {
  const _StreamQualitySync({required this.child});

  final Widget child;

  @override
  ConsumerState<_StreamQualitySync> createState() => _StreamQualitySyncState();
}

class _StreamQualitySyncState extends ConsumerState<_StreamQualitySync> {
  @override
  void initState() {
    super.initState();
    ref.listenManual<StreamQuality>(
      effectiveStreamQualityProvider,
      (_, quality) => ref.read(audioHandlerProvider).setStreamQuality(quality),
      fireImmediately: true,
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Transparent status bar and a navigation bar in the background colour, so
/// Pure black reaches the edge of the screen.
class _SystemBars extends StatelessWidget {
  const _SystemBars({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: context.colors.bg,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: child,
    );
  }
}

/// Shows the connect screen until a server is saved, then the sign in screen
/// until someone is signed in, then the app. An admin whom the server requires
/// to set up two-step verification sees only that setup (and Sign out) until
/// it is done.
///
/// The home screen is keyed by the server URL and the user, so switching
/// servers or accounts starts it fresh instead of showing pages loaded for
/// someone else. The audio handler is told about every change to the server
/// and the session so playback never mixes servers or outlives a sign out.
class ServerGate extends ConsumerStatefulWidget {
  const ServerGate({super.key});

  @override
  ConsumerState<ServerGate> createState() => _ServerGateState();
}

class _ServerGateState extends ConsumerState<ServerGate> {
  @override
  void initState() {
    super.initState();
    ref.listenManual<Uri?>(
      serverUrlProvider,
      (_, url) => ref.read(audioHandlerProvider).setServer(url),
      fireImmediately: true,
    );
    ref.listenManual<AuthState>(authProvider, (previous, state) {
      ref
          .read(audioHandlerProvider)
          .setSession(state is SignedIn ? state.session.token : null);
      if (previous is SignedIn && state is SignedOut) {
        // The next person to sign in must not find this one's queue.
        unawaited(ref.read(queueStoreProvider)?.clear() ?? Future.value());
        _showSignIn();
      } else if (previous is SignedIn &&
          !previous.mustEnroll &&
          state is SignedIn &&
          state.mustEnroll) {
        // An album or the player opened over the library would keep covering
        // the setup the server now requires.
        _showSignIn();
      }
    }, fireImmediately: true);
  }

  /// The gate swaps the library for the sign in view, but an album, the
  /// player or a dialog opened over the library is a route above the gate and
  /// would keep covering it. Close everything back to the gate.
  void _showSignIn() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
    });
  }

  @override
  Widget build(BuildContext context) {
    final server = ref.watch(serverUrlProvider);
    if (server == null) {
      final prefill = ref.watch(connectPrefillProvider);
      return ConnectServerView(key: ValueKey(prefill), prefillUrl: prefill);
    }
    return switch (ref.watch(authProvider)) {
      SignedOut(:final message) => LoginView(
        key: ValueKey(server.toString()),
        notice: message,
      ),
      SignedIn(:final session, mustEnroll: true) => TwoStepPage(
        key: ValueKey('enroll|$server|${session.username}'),
        forced: true,
      ),
      SignedIn(:final session) => HomeScreen(
        key: ValueKey('$server|${session.username}'),
      ),
    };
  }
}

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

/// The tabs of the app shell, in the order of the bar, with Ask in the middle.
/// Ask is always there: when the server has no assistant its page says so.
enum _Tab { library, search, assistant, playlists, settings }

class _HomeScreenState extends ConsumerState<HomeScreen>
    with WidgetsBindingObserver {
  _Tab _selected = _Tab.library;
  StreamSubscription<String>? _errorSub;
  QueueKeeper? _keeper;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_keepQueue());
    _errorSub = ref.read(audioHandlerProvider).playbackErrors.listen((message) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    });
    // Ask whether the assistant is on as soon as the app opens, so the Ask
    // page and Settings know by the time they are looked at.
    ref.listenManual(assistantAvailabilityProvider, (_, _) {});
  }

  /// Brings back the queue the last launch left, paused, and saves it from
  /// here on. It belongs to this server and user, as this screen does. The
  /// restored queue takes the quality for the network the phone is on, so it
  /// waits for the phone to say which that is.
  Future<void> _keepQueue() async {
    final store = ref.read(queueStoreProvider);
    final server = ref.read(serverUrlProvider);
    final auth = ref.read(authProvider);
    if (store == null || server == null || auth is! SignedIn) return;
    final handler = ref.read(audioHandlerProvider);
    try {
      await ref
          .read(networkKindProvider.future)
          .timeout(const Duration(seconds: 3));
    } on Object {
      // No answer from the phone: the quality for an unknown network stands.
    }
    if (!mounted) return;
    handler.setStreamQuality(ref.read(effectiveStreamQualityProvider));
    _keeper = QueueKeeper(
      handler: handler,
      store: store,
      scope: '$server|${auth.session.username}',
    )..start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _keeper?.flush();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _keeper?.stop();
    _errorSub?.cancel();
    super.dispose();
  }

  /// Ask, from the full player: opens the Assistant tab once the player has
  /// closed. The tab is always there; on a server without the assistant it
  /// says so (the player does not offer Ask then).
  void _openAssistant() {
    if (mounted) setState(() => _selected = _Tab.assistant);
  }

  /// The tabs opened so far. A tab is built the first time it is shown and
  /// kept after that.
  final Set<_Tab> _visited = {};

  // Library, Playlists and Settings open screens of their own. Each has its
  // own navigator so those screens sit inside the shell, above the mini
  // player and the tab bar, instead of covering them. The Assistant opens
  // only voice mode, which is meant to cover everything.
  Widget _page(_Tab tab, {required bool active}) {
    if (!_visited.contains(tab)) return const SizedBox.shrink();
    return switch (tab) {
      _Tab.library => TabNavigator(
        active: active,
        root: (_) => const Library(),
      ),
      _Tab.search => SearchView(
        onAsk: () => setState(() => _selected = _Tab.assistant),
      ),
      _Tab.playlists => TabNavigator(
        active: active,
        root: (_) => const PlaylistsView(),
      ),
      _Tab.assistant => AssistantPage(
        onUseSearch: () => setState(() => _selected = _Tab.search),
        onLeave: () {
          // A search handed over before the person said no is dropped, so it
          // is not sent if they say yes much later.
          ref.read(assistantHandoffProvider.notifier).take();
          setState(() => _selected = _Tab.library);
        },
      ),
      _Tab.settings => TabNavigator(
        active: active,
        root: (_) => const SettingsView(),
      ),
    };
  }

  static const _items = {
    _Tab.library: TempoNavItem(
      label: 'Library',
      icon: Icons.library_music_outlined,
      selectedIcon: Icons.library_music_rounded,
    ),
    _Tab.search: TempoNavItem(
      label: 'Search',
      icon: Icons.search_rounded,
      selectedIcon: Icons.search_rounded,
    ),
    _Tab.assistant: TempoNavItem(
      label: 'Ask',
      icon: Icons.auto_awesome_outlined,
      selectedIcon: Icons.auto_awesome_rounded,
    ),
    _Tab.playlists: TempoNavItem(
      label: 'Playlists',
      icon: Icons.queue_music_outlined,
      selectedIcon: Icons.queue_music_rounded,
    ),
    _Tab.settings: TempoNavItem(
      label: 'Settings',
      icon: Icons.settings_outlined,
      selectedIcon: Icons.settings_rounded,
    ),
  };

  /// Opens [tab]. The Ask tab asks the server again when the assistant was
  /// off, so one turned on since shows up without restarting the app.
  void _open(_Tab tab) {
    if (tab == _Tab.assistant &&
        !ref.read(assistantAvailabilityProvider).visible) {
      ref.read(assistantAvailabilityProvider.notifier).refresh();
    }
    setState(() => _selected = tab);
  }

  @override
  Widget build(BuildContext context) {
    // A question from another screen (the Queue sheet) goes to the Ask tab.
    // It stays in the provider for the chat to take, as the tab is only built
    // once it is opened. The tab is always there; with no assistant it says so.
    ref.listen<String?>(assistantAskProvider, (_, prompt) {
      if (prompt != null) setState(() => _selected = _Tab.assistant);
    });
    const tabs = _Tab.values;
    // Only build pages that have been visited.
    _visited.add(_selected);
    // The Ask page has its own Now playing card, and the chat box gets the
    // whole bottom. Playback goes on while this is hidden.
    final mini = _selected == _Tab.assistant
        ? null
        : MiniPlayer(onAsk: _openAssistant);
    final nav = TempoNavBar(
      selectedIndex: _selected.index,
      onSelected: (i) => _open(tabs[i]),
      items: [for (final tab in tabs) _items[tab]!],
    );
    return Scaffold(
      body: IndexedStack(
        index: _selected.index,
        children: [
          for (final tab in tabs) _page(tab, active: tab == _selected),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // On its side the phone is short, so the mini player and the
            // tabs share one row instead of stacking. The tabs keep their
            // place at the end whether or not the mini player shows.
            if (context.landscape)
              Row(
                children: [
                  Expanded(child: mini ?? const SizedBox.shrink()),
                  SizedBox(
                    width: TempoTokens.size.navBarLandscapeWidth,
                    child: nav,
                  ),
                ],
              )
            else ...[
              ?mini,
              nav,
            ],
            SizedBox(height: TempoTokens.space.xxs),
          ],
        ),
      ),
    );
  }
}
