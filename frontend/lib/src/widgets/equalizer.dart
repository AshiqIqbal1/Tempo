import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/src/audio/eq_store.dart';
import 'package:frontend/src/services/service.dart';
import 'package:frontend/src/theme/theme.dart';
import 'package:frontend/src/widgets/buttons.dart';
import 'package:frontend/src/widgets/sheet_handle.dart';
import 'package:just_audio/just_audio.dart';

const _bandHz = [60, 230, 910, 3600, 14000];

/// The most a band can be raised or lowered, in dB.
const _range = 15.0;

/// A screen reader's increase and decrease move a band by this much.
const _step = 1.0;

class EqualizerSheet extends ConsumerStatefulWidget {
  const EqualizerSheet({super.key});

  @override
  ConsumerState<EqualizerSheet> createState() => _EqualizerSheetState();
}

class _EqualizerSheetState extends ConsumerState<EqualizerSheet> {
  bool _enabled = false;
  String _activePreset = 'Flat';
  List<double> _gains = [0, 0, 0, 0, 0];
  AndroidEqualizerParameters? _params;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  Future<void> _loadState() async {
    final eq = ref.read(audioHandlerProvider).equalizer;
    final saved = await ref.read(eqStoreProvider).load();
    _activePreset = saved.preset;
    _enabled = saved.enabled;
    _gains = List.of(saved.gains);

    try {
      _params = await eq.parameters.timeout(const Duration(seconds: 3));
    } catch (_) {
      // no audio session yet — will apply when track plays
    }

    if (_enabled) {
      await eq.setEnabled(true);
    }

    _applyGains();
    if (mounted) setState(() => _ready = true);
  }

  void _applyGains() {
    final params = _params;
    if (params == null) return;
    final bands = params.bands;
    for (int i = 0; i < bands.length && i < _gains.length; i++) {
      bands[i].setGain(_gains[i]);
    }
  }

  Future<void> _saveState() => ref
      .read(eqStoreProvider)
      .save(
        EqSettings(
          enabled: _enabled,
          preset: _activePreset,
          gains: List.of(_gains),
        ),
      );

  void _selectPreset(String name) {
    final gains = eqPresets[name];
    if (gains == null) return;
    setState(() {
      _activePreset = name;
      _gains = List.of(gains);
    });
    _applyGains();
    _saveState();
  }

  void _setGain(int band, double gain) {
    if (!_enabled) return;
    final g = gain.clamp(-_range, _range).roundToDouble();
    if (g == _gains[band]) return;
    setState(() {
      _gains[band] = g;
      _activePreset = 'Custom';
    });
    _params?.bands[band].setGain(g);
  }

  @override
  Widget build(BuildContext context) {
    final eq = ref.read(audioHandlerProvider).equalizer;
    final c = context.colors;
    const t = TempoTokens.type;
    const sp = TempoTokens.space;
    final maxHeight =
        MediaQuery.of(context).size.height *
        TempoTokens.size.playerSheetFraction;

    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: DecoratedBox(
          key: const Key('eq-sheet'),
          decoration: BoxDecoration(
            color: c.surface1,
            borderRadius: TempoTokens.radius.sheetTop,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheetHandle(),
              Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    TempoTokens.size.gutter,
                    sp.xs,
                    TempoTokens.size.gutter,
                    sp.lg,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              header: true,
                              child: Text(
                                'Equalizer',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: t.titleMedium.copyWith(color: c.text),
                              ),
                            ),
                          ),
                          Switch(
                            value: _enabled,
                            onChanged: (v) {
                              eq.setEnabled(v);
                              setState(() => _enabled = v);
                              _saveState();
                            },
                          ),
                        ],
                      ),
                      SizedBox(height: sp.xs),
                      Wrap(
                        spacing: sp.xs,
                        runSpacing: sp.xs,
                        children: [
                          for (final name in eqPresets.keys)
                            TempoChip(
                              label: name,
                              selected: name == _activePreset,
                              onTap: () => _selectPreset(name),
                            ),
                        ],
                      ),
                      SizedBox(height: sp.md),
                      if (!_ready)
                        SizedBox(
                          height: TempoTokens.size.eqCurveHeight,
                          child: const Center(
                            child: CircularProgressIndicator(),
                          ),
                        )
                      else
                        _CurveCard(
                          gains: _gains,
                          enabled: _enabled,
                          onChanged: _setGain,
                          onChangeEnd: _saveState,
                        ),
                      SizedBox(height: sp.sm),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '$_activePreset · ${_gains.length} bands',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.bodySmall.copyWith(
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => _selectPreset('Flat'),
                            child: Text(
                              'Reset to flat',
                              style: t.chip.copyWith(
                                color: context.accent.color,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The five gains as a smooth curve on a card. Drag a point (or tap) to set
/// its band; when the equalizer is off the curve is muted and does not react.
class _CurveCard extends StatelessWidget {
  const _CurveCard({
    required this.gains,
    required this.enabled,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final List<double> gains;
  final bool enabled;
  final void Function(int band, double gain) onChanged;

  /// Called when a drag or tap ends, so settings are saved once per gesture.
  final VoidCallback onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const z = TempoTokens.size;
    const t = TempoTokens.type;
    final accent = context.accent.color;

    return DecoratedBox(
      key: const Key('eq-curve-card'),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: TempoTokens.radius.heroAll,
      ),
      child: Padding(
        padding: EdgeInsets.only(
          top: TempoTokens.space.md,
          bottom: TempoTokens.space.xs,
        ),
        child: Stack(
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: z.eqCurveHeight,
              child: CustomPaint(
                key: const Key('eq-curve'),
                painter: EqCurvePainter(
                  gains: List.of(gains),
                  enabled: enabled,
                  color: enabled ? accent : c.textTertiary,
                  zeroLine: c.outline,
                  point: enabled ? c.white : c.textSecondary,
                ),
              ),
            ),
            Row(
              children: [
                for (var i = 0; i < gains.length; i++)
                  Expanded(
                    child: _Band(
                      index: i,
                      gain: gains[i],
                      hz: _bandHz[i],
                      enabled: enabled,
                      onChanged: onChanged,
                      onChangeEnd: onChangeEnd,
                      labelStyle: t.caption.copyWith(color: c.textSecondary),
                      gainStyle: t.titleSmall.copyWith(
                        fontFamily: TempoType.display,
                        color: enabled ? c.text : c.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

String _gainText(double gain) {
  final g = gain.round();
  return g > 0 ? '+$g' : '$g';
}

String _hzText(int hz) {
  if (hz < 1000) return '$hz Hz';
  final k = hz / 1000;
  return '${k.toStringAsFixed(hz >= 10000 ? 0 : 1)}k Hz';
}

/// One band: a tall touch strip over the curve, and its gain and frequency
/// underneath.
class _Band extends StatelessWidget {
  const _Band({
    required this.index,
    required this.gain,
    required this.hz,
    required this.enabled,
    required this.onChanged,
    required this.onChangeEnd,
    required this.labelStyle,
    required this.gainStyle,
  });

  final int index;
  final double gain;
  final int hz;
  final bool enabled;
  final void Function(int band, double gain) onChanged;
  final VoidCallback onChangeEnd;
  final TextStyle labelStyle;
  final TextStyle gainStyle;

  void _at(double dy) => onChanged(
    index,
    EqCurvePainter.gainAt(dy, TempoTokens.size.eqCurveHeight),
  );

  @override
  Widget build(BuildContext context) {
    return Semantics(
      key: Key('eq-band-$index'),
      container: true,
      excludeSemantics: true,
      label: _hzText(hz),
      value: '${_gainText(gain)} dB',
      increasedValue: '${_gainText(gain + _step)} dB',
      decreasedValue: '${_gainText(gain - _step)} dB',
      onIncrease: enabled
          ? () {
              onChanged(index, gain + _step);
              onChangeEnd();
            }
          : null,
      onDecrease: enabled
          ? () {
              onChanged(index, gain - _step);
              onChangeEnd();
            }
          : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (d) => _at(d.localPosition.dy) : null,
        onVerticalDragStart: enabled ? (d) => _at(d.localPosition.dy) : null,
        onVerticalDragUpdate: enabled ? (d) => _at(d.localPosition.dy) : null,
        onTapUp: enabled ? (_) => onChangeEnd() : null,
        onTapCancel: enabled ? onChangeEnd : null,
        onVerticalDragEnd: enabled ? (_) => onChangeEnd() : null,
        onVerticalDragCancel: enabled ? onChangeEnd : null,
        child: Column(
          children: [
            SizedBox(height: TempoTokens.size.eqCurveHeight),
            SizedBox(height: TempoTokens.space.xxs),
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: TempoTokens.size.eqBand),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _gainText(gain),
                      key: Key('eq-gain-$index'),
                      maxLines: 1,
                      style: gainStyle,
                    ),
                    Text(
                      _hzText(hz),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: labelStyle,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Draws the gains as a curve through one point per band, with a fade under
/// it and a dashed line at 0 dB.
class EqCurvePainter extends CustomPainter {
  const EqCurvePainter({
    required this.gains,
    required this.enabled,
    required this.color,
    required this.zeroLine,
    required this.point,
  });

  final List<double> gains;
  final bool enabled;

  /// The curve and its fade: the accent, or a muted grey when off.
  final Color color;
  final Color zeroLine;
  final Color point;

  /// The gain a touch at [dy] (from the top of the curve) stands for.
  static double gainAt(double dy, double height) {
    final half = height / 2;
    final usable = half - TempoTokens.size.eqPoint;
    return ((half - dy) / usable * _range).clamp(-_range, _range);
  }

  double _y(double gain, double height) {
    final half = height / 2;
    final usable = half - TempoTokens.size.eqPoint;
    return half - gain.clamp(-_range, _range) / _range * usable;
  }

  @override
  void paint(Canvas canvas, Size size) {
    const z = TempoTokens.size;
    final n = gains.length;
    if (n == 0) return;
    final step = size.width / n;
    final pts = [
      for (var i = 0; i < n; i++)
        Offset((i + 0.5) * step, _y(gains[i], size.height)),
    ];

    // Dashed 0 dB line.
    final zeroPaint = Paint()
      ..color = zeroLine
      ..strokeWidth = 1;
    final mid = size.height / 2;
    for (var x = 0.0; x < size.width; x += z.eqDash + z.eqDashGap) {
      canvas.drawLine(
        Offset(x, mid),
        Offset(math.min(x + z.eqDash, size.width), mid),
        zeroPaint,
      );
    }

    // Smooth line through the points, level out to both edges.
    final line = Path()..moveTo(0, pts.first.dy);
    line.lineTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < n; i++) {
      final a = pts[i - 1];
      final b = pts[i];
      final handle = step / 2;
      line.cubicTo(a.dx + handle, a.dy, b.dx - handle, b.dy, b.dx, b.dy);
    }
    line.lineTo(size.width, pts.last.dy);

    final fill = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            color.withValues(alpha: TempoTokens.wash.strong),
            color.withValues(alpha: TempoTokens.wash.transparent),
          ],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      line,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = z.eqLine
        ..strokeJoin = StrokeJoin.round
        ..color = color,
    );
    for (final p in pts) {
      canvas.drawCircle(p, z.eqPoint, Paint()..color = point);
    }
  }

  @override
  bool shouldRepaint(EqCurvePainter old) =>
      old.enabled != enabled ||
      old.color != color ||
      old.zeroLine != zeroLine ||
      old.point != point ||
      !_sameGains(old.gains, gains);

  bool _sameGains(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
