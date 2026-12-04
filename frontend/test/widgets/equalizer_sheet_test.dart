import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/audio/eq_store.dart';
import 'package:frontend/src/widgets/equalizer.dart';

import '../support/fakes.dart';

void main() {
  testWidgets('preferences are written on slider release, not every tick', (
    tester,
  ) async {
    final store = FakeEqStore(const EqSettings(enabled: true));
    await tester.pumpWidget(
      host(
        const Scaffold(body: EqualizerSheet()),
        handler: FakeHandler(),
        eq: store,
      ),
    );
    await tester.pump(const Duration(seconds: 4)); // params wait times out
    await tester.pumpAndSettle();

    final zone = find.byKey(const Key('eq-band-0'));
    final gesture = await tester.startGesture(tester.getCenter(zone));
    for (var i = 1; i <= 6; i++) {
      await gesture.moveBy(const Offset(0, -10));
      await tester.pump();
    }
    expect(store.saves, 0);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(store.saves, 1);
    expect(store.stored.preset, 'Custom');
    expect(store.stored.gains.first, isNot(0));
  });
}
