import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/widgets/full_player.dart';
import 'package:tempo/src/widgets/mini_player.dart';

import '../assistant/ui_support.dart';
import '../support/screen_harness.dart';

/// The full player on a phone turned on its side: it fills the screen, the
/// cover on the left and everything else on the right, with nothing pushed
/// below the bottom edge. Portrait keeps its sheet.
void main() {
  setUpAll(() async {
    await loadBundledFonts();
    await TestCovers.prepare();
  });

  late AssistantUi ui;
  setUp(() => ui = AssistantUi());
  tearDown(() => ui.dispose());

  FakeHandler playing() {
    final q = [
      for (var i = 1; i <= 4; i++)
        track(i, title: 'Song $i', artist: 'Artist $i', album: 'Album $i'),
    ];
    return FakeHandler()..nowPlaying(q[0], queue: q);
  }

  Future<void> open(
    WidgetTester tester, {
    required double width,
    required double height,
    EdgeInsets insets = EdgeInsets.zero,
    double textScale = 1,
  }) async {
    SharedPreferences.setMockInitialValues({});
    setPhone(tester, width: width, height: height, textScale: textScale);
    final dpr = tester.view.devicePixelRatio;
    tester.view.padding = FakeViewPadding(
      left: insets.left * dpr,
      top: insets.top * dpr,
      right: insets.right * dpr,
      bottom: insets.bottom * dpr,
    );
    addTearDown(tester.view.resetPadding);
    await tester.pumpWidget(
      ui.app(
        const Scaffold(
          bottomNavigationBar: Column(
            mainAxisSize: MainAxisSize.min,
            children: [MiniPlayer()],
          ),
        ),
        handler: playing(),
      ),
    );
    await settleScreen(tester);
    await tester.tap(find.byKey(const Key('mini-card')));
    await settleScreen(tester);
    await tester.pump(const Duration(seconds: 1));
  }

  /// [key] is drawn whole inside the screen.
  void onScreen(WidgetTester tester, Key key, Size screen) {
    final r = tester.getRect(find.byKey(key));
    expect(r.top, greaterThanOrEqualTo(0), reason: '$key top');
    expect(r.bottom, lessThanOrEqualTo(screen.height), reason: '$key bottom');
    expect(r.left, greaterThanOrEqualTo(0), reason: '$key left');
    expect(r.right, lessThanOrEqualTo(screen.width), reason: '$key right');
  }

  final sizes = <String, (Size, EdgeInsets)>{
    '800x360': (const Size(800, 360), EdgeInsets.zero),
    '915x412': (const Size(915, 412), EdgeInsets.zero),
    '800x360 with system bars and a cutout': (
      const Size(800, 360),
      const EdgeInsets.fromLTRB(32, 24, 0, 16),
    ),
  };

  for (final MapEntry(key: name, value: (size, insets)) in sizes.entries) {
    testWidgets('landscape $name: fills the screen, nothing cut off', (
      tester,
    ) async {
      await open(
        tester,
        width: size.width,
        height: size.height,
        insets: insets,
      );
      expect(tester.takeException(), isNull);
      final page = tester.getRect(find.byKey(const Key('player-page')));
      expect(page, Offset.zero & size);
      for (final key in const [
        Key('player-cover'),
        Key('play-button'),
        Key('up-next-card'),
        Key('ask-button'),
      ]) {
        onScreen(tester, key, size);
      }
      // The cover sits beside the controls, clear of the cutout.
      final cover = tester.getRect(find.byKey(const Key('player-cover')));
      final play = tester.getRect(find.byKey(const Key('play-button')));
      expect(cover.right, lessThan(play.left));
      expect(cover.left, greaterThanOrEqualTo(insets.left));
      expect(find.byTooltip('Close player').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('landscape at a large font: no overflow', (tester) async {
    await open(tester, width: 800, height: 360, textScale: 1.6);
    expect(tester.takeException(), isNull);
    expect(find.byType(FullPlayer), findsOneWidget);
  });

  testWidgets('portrait keeps the sheet, 95% of the screen tall', (
    tester,
  ) async {
    await open(tester, width: 360, height: 800);
    final page = tester.getRect(find.byKey(const Key('player-page')));
    expect(page, const Rect.fromLTWH(0, 40, 360, 760));
    expect(
      tester.getRect(find.byKey(const Key('player-cover'))),
      const Rect.fromLTWH(36, 100, 288, 288),
    );
  });
}
