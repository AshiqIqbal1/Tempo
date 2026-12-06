import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/main.dart';
import 'package:tempo/src/views/connect_server.dart';
import 'package:tempo/src/views/login.dart';

import '../assistant/ui_support.dart';
import '../support/library_server.dart';
import '../support/screen_harness.dart';

/// Renders every main screen in landscape (and a portrait control) and writes
/// a PNG plus a findings line per render: layout overflows and tap targets
/// under 48 dp. Skipped unless TEMPO_CAPTURE_DIR is set, as pixels differ by
/// platform:
///   TEMPO_CAPTURE_DIR=/some/dir flutter test test/capture/landscape_capture_test.dart
final _dir = Platform.environment['TEMPO_CAPTURE_DIR'];

/// A phone size to render at. [keyboard] is the height the open keyboard
/// takes and [insets] what the system bars and a camera cutout take, in dp.
typedef _Size = ({
  String name,
  double w,
  double h,
  double keyboard,
  EdgeInsets insets,
});

const _portrait = (
  name: 'portrait',
  w: 360.0,
  h: 800.0,
  keyboard: 0.0,
  insets: EdgeInsets.zero,
);
const _land800 = (
  name: 'land-800x360',
  w: 800.0,
  h: 360.0,
  keyboard: 0.0,
  insets: EdgeInsets.zero,
);
const _land915 = (
  name: 'land-915x412',
  w: 915.0,
  h: 412.0,
  keyboard: 0.0,
  insets: EdgeInsets.zero,
);

/// A status bar on top, a cutout on the left and the gesture bar below.
const _landInsets = (
  name: 'land-insets',
  w: 800.0,
  h: 360.0,
  keyboard: 0.0,
  insets: EdgeInsets.fromLTRB(32, 24, 0, 16),
);
const _landKeys = (
  name: 'land-keyboard',
  w: 915.0,
  h: 412.0,
  keyboard: 190.0,
  insets: EdgeInsets.zero,
);

const _all = <_Size>[_portrait, _land800, _land915, _landInsets];
const _withKeys = <_Size>[
  ...[_portrait, _land800, _land915, _landInsets],
  _landKeys,
];

Future<http.Response> Function(http.Request) _respond() {
  final server = LibraryServer()
    ..albums = libraryAlbums(8)
    ..artists = libraryArtists(6)
    ..playlists = [
      {'id': 1, 'name': 'Gym', 'track_count': 12},
    ];
  return (req) async {
    switch (req.url.path) {
      case '/albums/tracks':
      case '/playlists/1/tracks':
        return jsonResponse(manyTracks(12));
      case '/tracks/search':
        return jsonResponse(manyTracks(8));
      case '/health':
        return jsonResponse({'status': 'ok'});
    }
    return server.call(req);
  };
}

FakeHandler _playing() {
  final q = [
    for (var i = 1; i <= 6; i++)
      track(
        i,
        title: 'Song $i',
        artist: 'Artist $i',
        album: 'Album $i',
        accent: '#3FD6D3',
      ),
  ];
  return FakeHandler()..nowPlaying(q[0], queue: q);
}

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const Key('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.5);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_dir/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      200,
      scrollable: find.byType(Scrollable).hitTestable().first,
    );
  }
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target.first, warnIfMissed: false);
  await settleScreen(tester);
}

/// One screen: how to show it, and whether a text field takes the keyboard.
typedef _Screen = ({
  String name,
  List<_Size> sizes,
  Future<void> Function(WidgetTester, AssistantUi) open,
});

Future<void> _shell(WidgetTester tester, AssistantUi ui) async {
  await tester.pumpWidget(
    RepaintBoundary(
      key: const Key('shot'),
      child: ui.app(const HomeScreen(), handler: _playing()),
    ),
  );
  await settleScreen(tester);
}

Future<void> _bare(WidgetTester tester, AssistantUi ui, Widget home) async {
  await tester.pumpWidget(
    RepaintBoundary(key: const Key('shot'), child: ui.app(home)),
  );
  await settleScreen(tester);
}

Future<void> _focus(WidgetTester tester) async {
  final field = find.byType(EditableText);
  if (field.evaluate().isEmpty) return;
  await tester.showKeyboard(field.first);
  await settleScreen(tester);
}

final _screens = <_Screen>[
  (name: '01-library', sizes: _all, open: _shell),
  (
    name: '02-search',
    sizes: _withKeys,
    open: (t, ui) async {
      await _shell(t, ui);
      await _tap(t, find.byIcon(Icons.search_rounded));
    },
  ),
  (
    name: '03-album',
    sizes: _all,
    open: (t, ui) async {
      await _shell(t, ui);
      await _tap(t, find.byKey(const Key('recent-album-1')));
    },
  ),
  (
    name: '04-artist',
    sizes: _all,
    open: (t, ui) async {
      await _shell(t, ui);
      await _tap(t, find.byKey(const Key('artist-circle-Artist 1')));
    },
  ),
  (
    name: '05-full-player',
    sizes: _all,
    open: (t, ui) async {
      await _shell(t, ui);
      await _tap(t, find.byKey(const Key('mini-card')));
    },
  ),
  (
    name: '06-queue',
    sizes: _all,
    open: (t, ui) async {
      await _shell(t, ui);
      await _tap(t, find.byKey(const Key('mini-card')));
      final next = find.byKey(const Key('up-next-card'));
      await _tap(
        t,
        next.evaluate().isNotEmpty ? next : find.byTooltip('Queue'),
      );
    },
  ),
  (
    name: '07-ask-chat',
    sizes: _withKeys,
    open: (t, ui) async {
      await _shell(t, ui);
      await _tap(t, find.byIcon(Icons.auto_awesome_outlined));
    },
  ),
  (
    name: '08-voice',
    sizes: _all,
    open: (t, ui) async {
      await _shell(t, ui);
      await _tap(t, find.byIcon(Icons.auto_awesome_outlined));
      await _tap(t, find.byKey(const Key('assistant-voice')));
      await settleUi(t, rounds: 12);
    },
  ),
  (
    name: '09-settings',
    sizes: _all,
    open: (t, ui) async {
      await _shell(t, ui);
      await _tap(t, find.byIcon(Icons.settings_outlined));
    },
  ),
  (
    name: '10-connect',
    sizes: _withKeys,
    open: (t, ui) => _bare(t, ui, const ConnectServerView()),
  ),
  (
    name: '11-sign-in',
    sizes: _withKeys,
    open: (t, ui) => _bare(t, ui, const LoginView()),
  ),
];

void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
    final icons = File(
      '${Platform.environment['FLUTTER_ROOT'] ?? '/opt/homebrew/share/flutter'}'
      '/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
      await loader.load();
    }
  });
  if (_dir == null) {
    test('captures are skipped without TEMPO_CAPTURE_DIR', () {}, skip: true);
    return;
  }
  final label = Platform.environment['TEMPO_CAPTURE_LABEL'] ?? 'shot';
  for (final screen in _screens) {
    for (final size in screen.sizes) {
      final name = '${screen.name}--${size.name}';
      clientTestWidgets('landscape $name', (tester) async {
        SharedPreferences.setMockInitialValues({});
        setPhone(tester, width: size.w, height: size.h);
        final dpr = tester.view.devicePixelRatio;
        final i = size.insets;
        tester.view.padding = FakeViewPadding(
          left: i.left * dpr,
          top: i.top * dpr,
          right: i.right * dpr,
          bottom: i.bottom * dpr,
        );
        final errors = <String>[];
        final previous = FlutterError.onError;
        FlutterError.onError = (details) {
          final text = details.exceptionAsString().split('\n').first;
          errors.add(text);
        };
        final ui = AssistantUi();
        try {
          await screen.open(tester, ui);
          if (size.keyboard > 0) {
            await _focus(tester);
            tester.view.viewInsets = FakeViewPadding(
              bottom: size.keyboard * tester.view.devicePixelRatio,
            );
            await settleScreen(tester);
          }
          await tester.pump(const Duration(seconds: 1));
          final targets = await androidTapTargetGuideline.evaluate(tester);
          await _shot(tester, '$label/$name');
          File('$_dir/$label/findings.jsonl').writeAsStringSync(
            '${jsonEncode({'screen': screen.name, 'size': size.name, 'overflows': errors.toSet().toList(), 'tapTargets': targets.passed ? null : targets.reason})}\n',
            mode: FileMode.append,
          );
        } finally {
          FlutterError.onError = previous;
          tester.view.resetViewInsets();
          tester.view.resetPadding();
          await tester.pumpWidget(const SizedBox());
          ui.dispose();
        }
      }, respond: _respond());
    }
  }
}
