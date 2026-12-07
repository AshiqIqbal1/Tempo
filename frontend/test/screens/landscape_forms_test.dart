import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/views/connect_server.dart';
import 'package:tempo/src/views/login.dart';

import '../support/screen_harness.dart';

/// Connect to server and Sign in on a phone turned on its side: the form
/// keeps a readable width, centred, instead of stretching across the screen,
/// and its button shows without scrolling. Portrait is as it was.
void main() {
  setUpAll(loadBundledFonts);

  final respond = routes({
    '/health': {'status': 'ok'},
  });

  Future<void> show(
    WidgetTester tester,
    Widget page, {
    required double width,
    required double height,
    double textScale = 1,
  }) async {
    setPhone(tester, width: width, height: height, textScale: textScale);
    await tester.pumpWidget(host(page));
    await settleScreen(tester);
  }

  final forms = <String, (Widget, String)>{
    'connect': (const ConnectServerView(), 'Connect'),
    'sign in': (const LoginView(), 'Sign in'),
  };

  for (final MapEntry(key: name, value: (page, action)) in forms.entries) {
    for (final size in const [Size(800, 360), Size(915, 412)]) {
      clientTestWidgets('$name, landscape $size: a centred, capped form', (
        tester,
      ) async {
        await show(tester, page, width: size.width, height: size.height);
        expect(tester.takeException(), isNull);
        final field = tester.getRect(find.byType(TextField).first);
        expect(field.width, lessThanOrEqualTo(480));
        expect((field.center.dx - size.width / 2).abs(), lessThan(1));
        final button = find.widgetWithText(FilledButton, action);
        expect(button.hitTestable(), findsOneWidget);
        expect(tester.getRect(button).bottom, lessThanOrEqualTo(size.height));
      }, respond: respond);
    }

    clientTestWidgets('$name, landscape at the largest font: no overflow', (
      tester,
    ) async {
      await show(tester, page, width: 800, height: 360, textScale: 2);
      expect(tester.takeException(), isNull);
    }, respond: respond);

    clientTestWidgets('$name, portrait: the form spans the phone', (
      tester,
    ) async {
      await show(tester, page, width: 360, height: 800);
      final field = tester.getRect(find.byType(TextField).first);
      expect(field.left, 24);
      expect(field.width, 312);
    }, respond: respond);
  }
}
