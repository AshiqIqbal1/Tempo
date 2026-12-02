import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:frontend/src/audio/handler.dart';
import 'package:frontend/src/services/server_config.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/views/connect_server.dart';
import 'package:frontend/src/views/library.dart';
import 'package:frontend/src/views/playlists.dart';
import 'package:frontend/src/views/search.dart';
import 'package:frontend/src/views/settings.dart';
import 'package:frontend/src/widgets/mini_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

late TempoAudioHandler _audioHandler;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFF0A0A0A),
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  final prefs = await SharedPreferences.getInstance();

  _audioHandler = await AudioService.init(
    builder: () => TempoAudioHandler(),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.example.frontend.channel.audio',
      androidNotificationChannelName: 'Tempo',
      androidNotificationOngoing: true,
    ),
  );

  runApp(
    ProviderScope(
      overrides: [
        audioHandlerProvider.overrideWithValue(_audioHandler),
        sharedPreferencesProvider.overrideWithValue(prefs),
      ],
      child: const TempoApp(),
    ),
  );
}

class TempoApp extends StatelessWidget {
  const TempoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0A0A0A),
        textTheme: GoogleFonts.poppinsTextTheme(ThemeData.dark().textTheme),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1DB954),
          brightness: Brightness.dark,
          surface: const Color(0xFF0A0A0A),
        ),
        progressIndicatorTheme: const ProgressIndicatorThemeData(
          color: Colors.white,
        ),
        snackBarTheme: SnackBarThemeData(
          backgroundColor: const Color(0xFF2A2A2A),
          contentTextStyle: const TextStyle(color: Colors.white),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          behavior: SnackBarBehavior.floating,
        ),
      ),
      home: const ServerGate(),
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
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const MiniPlayer(),
          Theme(
            data: Theme.of(context).copyWith(
              navigationBarTheme: const NavigationBarThemeData(elevation: 0),
            ),
            child: NavigationBar(
              backgroundColor: const Color(0xFF0A0A0A),
              indicatorColor: Colors.white.withValues(alpha: 0.1),
              selectedIndex: _currentIndex,
              onDestinationSelected: (i) => setState(() => _currentIndex = i),
              height: 60,
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.library_music_outlined),
                  selectedIcon: Icon(Icons.library_music),
                  label: 'Library',
                ),
                NavigationDestination(
                  icon: Icon(Icons.search_outlined),
                  selectedIcon: Icon(Icons.search),
                  label: 'Search',
                ),
                NavigationDestination(
                  icon: Icon(Icons.queue_music_outlined),
                  selectedIcon: Icon(Icons.queue_music),
                  label: 'Playlists',
                ),
                NavigationDestination(
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings),
                  label: 'Settings',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
