import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/audio/handler.dart';
import 'package:frontend/src/audio/stream_quality.dart';
import 'package:frontend/src/audio/stream_quality_providers.dart';
import 'package:frontend/src/services/server_config.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/theme/appearance.dart';
import 'package:frontend/src/theme/appearance_providers.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/views/connect_server.dart';
import 'package:frontend/src/views/library.dart';
import 'package:frontend/src/views/playlists.dart';
import 'package:frontend/src/views/search.dart';
import 'package:frontend/src/views/settings.dart';
import 'package:frontend/src/widgets/accent_scope.dart';
import 'package:frontend/src/widgets/mini_player.dart';
import 'package:frontend/src/widgets/nav_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

late TempoAudioHandler _audioHandler;

const tempoAudioServiceConfig = AudioServiceConfig(
  androidNotificationChannelId: 'com.example.frontend.channel.audio',
  androidNotificationChannelName: 'Tempo',
  androidNotificationOngoing: true,
  androidNotificationIcon: 'drawable/ic_stat_tempo',
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final prefs = await SharedPreferences.getInstance();

  _audioHandler = await AudioService.init(
    builder: () => TempoAudioHandler(),
    config: tempoAudioServiceConfig,
  );

  runApp(
    ProviderScope(
      overrides: [
        audioHandlerProvider.overrideWithValue(_audioHandler),
        sharedPreferencesProvider.overrideWithValue(prefs),
        appearanceStorageProvider.overrideWithValue(
          PrefsAppearanceStorage(prefs),
        ),
        streamingStorageProvider.overrideWithValue(
          PrefsStreamingStorage(prefs),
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
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTempoTheme(
        pureBlack: appearance.pureBlack,
        motion: appearance.motion,
      ),
      themeAnimationDuration: appearance.motion
          ? kThemeAnimationDuration
          : Duration.zero,
      // Every route, sheet and dialog sits under the accent of what is
      // playing, and the system bars follow the background.
      builder: (context, child) => _StreamQualitySync(
        child: _SystemBars(
          child: NowPlayingAccentScope(child: child ?? const SizedBox.shrink()),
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

/// Shows the connect screen until a server is saved, then the app.
///
/// The home screen is keyed by the server URL, so switching servers starts
/// it fresh instead of showing pages loaded from the old server. The audio
/// handler is told about every change so playback never mixes servers.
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
  }

  @override
  Widget build(BuildContext context) {
    final server = ref.watch(serverUrlProvider);
    if (server == null) return const ConnectServerView();
    return HomeScreen(key: ValueKey(server.toString()));
  }
}

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  int _currentIndex = 0;
  StreamSubscription<String>? _errorSub;

  @override
  void initState() {
    super.initState();
    _errorSub = ref.read(audioHandlerProvider).playbackErrors.listen((message) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    });
  }

  @override
  void dispose() {
    _errorSub?.cancel();
    super.dispose();
  }

  final _navigatorKey = GlobalKey<NavigatorState>();
  final Map<int, Widget> _pageCache = {};

  Widget _getPage(int index) {
    return _pageCache.putIfAbsent(index, () {
      switch (index) {
        case 0:
          return const Library();
        case 1:
          return const SearchView();
        case 2:
          return Navigator(
            key: _navigatorKey,
            onGenerateRoute: (_) =>
                MaterialPageRoute(builder: (_) => const PlaylistsView()),
          );
        case 3:
          return const SettingsView();
        default:
          return const SizedBox.shrink();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    // Only build pages that have been visited
    if (!_pageCache.containsKey(_currentIndex)) {
      _getPage(_currentIndex);
    }
    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: List.generate(
          4,
          (i) => _pageCache.containsKey(i)
              ? _pageCache[i]!
              : const SizedBox.shrink(),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const MiniPlayer(),
            TempoNavBar(
              selectedIndex: _currentIndex,
              onSelected: (i) => setState(() => _currentIndex = i),
              items: const [
                TempoNavItem(
                  label: 'Library',
                  icon: Icons.library_music_outlined,
                  selectedIcon: Icons.library_music_rounded,
                ),
                TempoNavItem(
                  label: 'Search',
                  icon: Icons.search_rounded,
                  selectedIcon: Icons.search_rounded,
                ),
                TempoNavItem(
                  label: 'Playlists',
                  icon: Icons.queue_music_outlined,
                  selectedIcon: Icons.queue_music_rounded,
                ),
                TempoNavItem(
                  label: 'Settings',
                  icon: Icons.settings_outlined,
                  selectedIcon: Icons.settings_rounded,
                ),
              ],
            ),
            SizedBox(height: TempoTokens.space.xxs),
          ],
        ),
      ),
    );
  }
}
