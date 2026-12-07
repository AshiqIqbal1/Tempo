import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/theme/theme.dart';
import 'package:tempo/src/widgets/buttons.dart';

Widget _app(Widget child) => MaterialApp(
  theme: buildTempoTheme(),
  home: Scaffold(body: Center(child: child)),
);

void main() {
  const c = TempoTokens.colors;

  Material surfaceOf(WidgetTester tester) => tester.widget<Material>(
    find.descendant(
      of: find.byType(PillButton),
      matching: find.byType(Material),
    ),
  );

  testWidgets('a pill is the standard button height unless told otherwise', (
    tester,
  ) async {
    await tester.pumpWidget(_app(PillButton(label: 'Play', onPressed: () {})));
    expect(tester.getSize(find.byType(FilledButton)).height, 48);
  });

  testWidgets('a pill can be taller', (tester) async {
    await tester.pumpWidget(
      _app(PillButton(label: 'Play', height: 52, onPressed: () {})),
    );
    expect(tester.getSize(find.byType(FilledButton)).height, 52);
  });

  testWidgets('an outlined pill can be taller too', (tester) async {
    await tester.pumpWidget(
      _app(
        PillButton(label: 'More', primary: false, height: 52, onPressed: () {}),
      ),
    );
    expect(tester.getSize(find.byType(OutlinedButton)).height, 52);
  });

  testWidgets('a tonal pill is the panel colour with the page text on it', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(PillButton(label: 'Shuffle', tonal: true, onPressed: () {})),
    );
    expect(find.byType(OutlinedButton), findsNothing);
    expect(surfaceOf(tester).color, c.surface2);
    final text = tester.widget<Text>(find.text('Shuffle'));
    final ink = DefaultTextStyle.of(tester.element(find.text('Shuffle')));
    expect(text.style?.color ?? ink.style.color, c.text);
  });

  testWidgets('a tonal pill still takes a tap and keeps the pill shape', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      _app(PillButton(label: 'Shuffle', tonal: true, onPressed: () => taps++)),
    );
    await tester.tap(find.text('Shuffle'));
    expect(taps, 1);
    expect(surfaceOf(tester).shape, isA<StadiumBorder>());
  });

  testWidgets('a plain primary pill is still the accent colour', (
    tester,
  ) async {
    await tester.pumpWidget(_app(PillButton(label: 'Play', onPressed: () {})));
    expect(surfaceOf(tester).color, isNot(c.surface2));
    expect(surfaceOf(tester).color, buildTempoTheme().colorScheme.primary);
  });
}
