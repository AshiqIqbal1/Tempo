import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/src/widgets/waveform.dart';

List<int> _peaks([int v = 128]) => List.filled(120, v);

void main() {
  const size = Size(300, 72);

  group('layoutWaveform', () {
    test('there is one bar per peak, 120 in all', () {
      final bars = layoutWaveform(size, _peaks(), 0);
      expect(bars, hasLength(120));
    });

    test('bars run left to right and stay inside the box', () {
      final bars = layoutWaveform(size, _peaks(), 0);
      for (var i = 0; i < bars.length; i++) {
        final r = bars[i].rect;
        expect(r.left, greaterThanOrEqualTo(0), reason: 'bar $i');
        expect(r.right, lessThanOrEqualTo(size.width + 1e-9), reason: 'bar $i');
        expect(r.top, greaterThanOrEqualTo(0), reason: 'bar $i');
        expect(
          r.bottom,
          lessThanOrEqualTo(size.height + 1e-9),
          reason: 'bar $i',
        );
        if (i > 0) {
          expect(r.left, greaterThan(bars[i - 1].rect.left), reason: 'bar $i');
        }
      }
    });

    test('bars are centred on the middle line', () {
      final bars = layoutWaveform(size, _peaks(200), 0);
      for (final b in bars) {
        expect(b.rect.center.dy, closeTo(size.height / 2, 1e-9));
      }
    });

    test('full scale fills the height and silence is a thin line', () {
      final loud = layoutWaveform(size, _peaks(255), 0);
      expect(loud.first.rect.height, closeTo(size.height, 1e-9));

      final silent = layoutWaveform(size, _peaks(0), 0);
      expect(silent.first.rect.height, closeTo(kWaveformMinBar, 1e-9));
    });

    test('bar height follows the peak value', () {
      final half = layoutWaveform(size, _peaks(128), 0).first.rect.height;
      expect(half, closeTo(size.height * 128 / 255, 1e-9));
    });

    test('the played part is the bars before the progress point', () {
      final bars = layoutWaveform(size, _peaks(), 0.5);
      expect(bars.where((b) => b.played), hasLength(60));
      expect(bars.take(60).every((b) => b.played), isTrue);
      expect(bars.skip(60).any((b) => b.played), isFalse);
    });

    test('nothing is played at the start, everything at the end', () {
      expect(layoutWaveform(size, _peaks(), 0).where((b) => b.played), isEmpty);
      expect(
        layoutWaveform(size, _peaks(), 1).where((b) => b.played),
        hasLength(120),
      );
    });

    test('progress outside 0..1 is clamped', () {
      expect(
        layoutWaveform(size, _peaks(), -0.4).where((b) => b.played),
        isEmpty,
      );
      expect(
        layoutWaveform(size, _peaks(), 3).where((b) => b.played),
        hasLength(120),
      );
    });

    test('a tiny box still lays out 120 bars without negative widths', () {
      final bars = layoutWaveform(const Size(40, 20), _peaks(), 0.3);
      expect(bars, hasLength(120));
      expect(bars.every((b) => b.rect.width >= 0), isTrue);
    });
  });

  testWidgets('WaveformView paints under the waveform key', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 300,
            height: kWaveformHeight,
            child: WaveformView(
              peaks: _peaks(),
              progress: 0.25,
              played: Colors.teal,
              unplayed: Colors.white24,
            ),
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('waveform')), findsOneWidget);
    expect(tester.getSize(find.byKey(const Key('waveform'))).height, 72);
  });
}
