import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/audio/handler.dart';
import 'package:tempo/src/widgets/queue_view.dart';

import '../support/fakes.dart';

void main() {
  testWidgets('queue shows the shuffled upcoming order', (tester) async {
    final handler = FakeHandler()
      ..fakeCurrent = trackModel(1)
      ..fakeUpcoming = [
        QueueEntry(4, trackModel(4)),
        QueueEntry(2, trackModel(2)),
        QueueEntry(3, trackModel(3)),
      ];
    await tester.pumpWidget(
      host(const Scaffold(body: QueueSheet()), handler: handler),
    );
    final ys = [
      4,
      2,
      3,
    ].map((i) => tester.getTopLeft(find.text('Track $i')).dy).toList();
    expect(ys[0] < ys[1] && ys[1] < ys[2], isTrue);
    expect(find.text('3 upcoming \u00b7 9 min'), findsOneWidget);
  });
}
