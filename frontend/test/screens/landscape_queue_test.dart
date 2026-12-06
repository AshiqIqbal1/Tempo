import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tempo/src/widgets/mini_player.dart';
import 'package:tempo/src/widgets/queue_row.dart';

import '../assistant/ui_support.dart';
import '../support/screen_harness.dart';

/// The Queue on a phone turned on its side: the title, the tools and the
/// playing song on the left, the songs up next beside them, so the list is
/// not squeezed under the header. Portrait keeps one column.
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
      for (var i = 1; i <= 8; i++)
        track(i, title: 'Song $i', artist: 'Artist $i', album: 'Album $i'),
    ];
    return FakeHandler()..nowPlaying(q[0], queue: q);
  }

  Future<void> openQueue(
    WidgetTester tester, {
    required double width,
    required double height,
    double textScale = 1,
  }) async {
    SharedPreferences.setMockInitialValues({});
    setPhone(tester, width: width, height: height, textScale: textScale);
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
    await tester.tap(find.byKey(const Key('up-next-card')));
    await settleScreen(tester);
    await tester.pump(const Duration(seconds: 1));
  }

  for (final size in const [Size(800, 360), Size(915, 412)]) {
    testWidgets('landscape $size: up next beside the playing song', (
      tester,
    ) async {
      await openQueue(tester, width: size.width, height: size.height);
      expect(tester.takeException(), isNull);
      final sheet = tester.getRect(find.byKey(const Key('queue-sheet')));
      expect(sheet.width, size.width);
      final now = tester.getRect(find.byKey(const Key('queue-now-playing')));
      final rows = find.byType(QueueRow).hitTestable();
      expect(rows.evaluate().length, greaterThanOrEqualTo(3));
      expect(tester.getRect(rows.first).left, greaterThanOrEqualTo(now.right));
      expect(now.bottom, lessThanOrEqualTo(size.height));
      expect(find.text('Shuffle').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('landscape at the largest font: no overflow', (tester) async {
    await openQueue(tester, width: 800, height: 360, textScale: 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('portrait keeps one column', (tester) async {
    await openQueue(tester, width: 360, height: 800);
    final now = tester.getRect(find.byKey(const Key('queue-now-playing')));
    final first = tester.getRect(find.byType(QueueRow).first);
    expect(first.top, greaterThanOrEqualTo(now.bottom));
    expect(
      tester.getRect(find.byKey(const Key('queue-sheet'))),
      const Rect.fromLTWH(0, 80, 360, 720),
    );
  });
}
