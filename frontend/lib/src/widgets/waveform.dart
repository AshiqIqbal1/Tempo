import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The height of the drawn waveform, from the S08 B mockup (72 dp).
const double kWaveformHeight = 72;

/// Space between two bars. The server sends 120 peaks, so the bars are thin
/// and the gap is kept to a pixel to leave them room.
const double kWaveformGap = 1;

/// The shortest bar, so a silent passage is a visible line, not a gap.
const double kWaveformMinBar = 2;

/// One bar of a laid-out waveform.
class WaveformBar {
  const WaveformBar(this.rect, this.played);

  final Rect rect;

  /// Whether the bar is before the playback position.
  final bool played;
}

/// Lays out one bar per peak across [size], centred on its middle line. A
/// peak of 255 fills the height, 0 gives the shortest bar, and bars before
/// [progress] (0 to 1) are played.
List<WaveformBar> layoutWaveform(Size size, List<int> peaks, double progress) {
  final n = peaks.length;
  if (n == 0) return const [];
  final p = progress.clamp(0.0, 1.0);
  final gaps = kWaveformGap * (n - 1);
  final barWidth = math.max(0.0, (size.width - gaps) / n);
  final minBar = math.min(kWaveformMinBar, size.height);
  final bars = <WaveformBar>[];
  for (var i = 0; i < n; i++) {
    final value = peaks[i].clamp(0, 255).toDouble();
    final height = math.max(minBar, size.height * value / 255);
    final left = i * (barWidth + kWaveformGap);
    final top = (size.height - height) / 2;
    bars.add(
      WaveformBar(Rect.fromLTWH(left, top, barWidth, height), i / n < p),
    );
  }
  return bars;
}

/// A waveform of [peaks]: bars before [progress] in [played], the rest in
/// [unplayed]. It only draws; seeking is handled by the seek bar around it.
class WaveformView extends StatelessWidget {
  const WaveformView({
    super.key,
    required this.peaks,
    required this.progress,
    required this.played,
    required this.unplayed,
  });

  final List<int> peaks;
  final double progress;
  final Color played;
  final Color unplayed;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      key: const Key('waveform'),
      painter: _WaveformPainter(
        peaks: peaks,
        progress: progress,
        played: played,
        unplayed: unplayed,
      ),
      size: Size.infinite,
    );
  }
}

class _WaveformPainter extends CustomPainter {
  _WaveformPainter({
    required this.peaks,
    required this.progress,
    required this.played,
    required this.unplayed,
  });

  final List<int> peaks;
  final double progress;
  final Color played;
  final Color unplayed;

  @override
  void paint(Canvas canvas, Size size) {
    final playedPaint = Paint()..color = played;
    final unplayedPaint = Paint()..color = unplayed;
    for (final bar in layoutWaveform(size, peaks, progress)) {
      final rrect = RRect.fromRectAndRadius(
        bar.rect,
        Radius.circular(bar.rect.width / 2),
      );
      canvas.drawRRect(rrect, bar.played ? playedPaint : unplayedPaint);
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter old) =>
      !identical(old.peaks, peaks) ||
      old.progress != progress ||
      old.played != played ||
      old.unplayed != unplayed;
}
