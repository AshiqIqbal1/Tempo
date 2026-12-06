import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/views/assistant/voice_page.dart';

import '../assistant/ui_support.dart';
import '../support/screen_harness.dart' show loadBundledFonts, setPhone;

/// Voice mode on a phone turned on its side: the orb and its words sit side
/// by side, so the short screen holds both without overflowing. Portrait
/// keeps the words under the orb.
class _Opener extends StatelessWidget {
  const _Opener();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: ElevatedButton(
        key: const Key('open-voice'),
        onPressed: () => Navigator.of(
          context,
          rootNavigator: true,
        ).push(voicePageRoute(context)),
        child: const Text('voice'),
      ),
    ),
  );
}

void main() {
  setUpAll(loadBundledFonts);

  late AssistantUi ui;
  setUp(() => ui = AssistantUi());
  tearDown(() => ui.dispose());

  Future<void> openVoice(
    WidgetTester tester, {
    required double width,
    required double height,
    EdgeInsets insets = EdgeInsets.zero,
    double textScale = 1,
  }) async {
    setPhone(tester, width: width, height: height, textScale: textScale);
    final dpr = tester.view.devicePixelRatio;
    tester.view.padding = FakeViewPadding(
      left: insets.left * dpr,
      top: insets.top * dpr,
      right: insets.right * dpr,
      bottom: insets.bottom * dpr,
    );
    addTearDown(tester.view.resetPadding);
    await tester.pumpWidget(ui.app(const _Opener()));
    await settleUi(tester);
    await tester.tap(find.byKey(const Key('open-voice')));
    await settleUi(tester, rounds: 12);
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
    testWidgets('landscape $name: orb and words side by side', (tester) async {
      await openVoice(
        tester,
        width: size.width,
        height: size.height,
        insets: insets,
      );
      expect(tester.takeException(), isNull);
      final orb = tester.getRect(find.byKey(const Key('voice-orb')));
      final say = tester.getRect(find.byKey(const Key('voice-say')));
      expect(orb.right, lessThanOrEqualTo(say.left));
      expect(orb.top, greaterThanOrEqualTo(insets.top));
      expect(orb.bottom, lessThanOrEqualTo(size.height - insets.bottom));
      expect(find.byKey(const Key('voice-hint')).hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('landscape at a large font: no overflow', (tester) async {
    await openVoice(tester, width: 800, height: 360, textScale: 1.6);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('portrait keeps the words under the orb', (tester) async {
    await openVoice(tester, width: 360, height: 800);
    final orb = tester.getRect(find.byKey(const Key('voice-orb')));
    final say = tester.getRect(find.byKey(const Key('voice-say')));
    expect(say.top, greaterThanOrEqualTo(orb.bottom));
    expect(orb.width, 250);
    await tester.pumpWidget(const SizedBox());
  });
}
